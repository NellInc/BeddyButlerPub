#!/usr/bin/env python3
"""Reproducible Beddy Butler explainer audio synthesis, mixing, and audio-bound VTT pipeline.

Credentials are read transiently from macOS Keychain into memory and never logged or written.
"""
import argparse
import base64
import difflib
import hashlib
import json
import math
import os
import pathlib
import re
import shutil
import struct
import subprocess
import wave

import requests

ROOT = pathlib.Path(__file__).resolve().parent
REPO = ROOT.parents[1]
SCRATCH = pathlib.Path(
    os.environ.get('BEDDY_EXPLAINER_SCRATCH') or (REPO / 'build' / 'explainer-scratch')
)
API = 'https://openrouter.ai/api/v1'
FFMPEG = shutil.which('ffmpeg') or 'ffmpeg'
FFPROBE = shutil.which('ffprobe') or 'ffprobe'
RATE = 48000
NARRATION_OFFSET_S = 1.8
OUTRO_TAIL_S = 3.4


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def write_json(path: pathlib.Path, obj) -> None:
    tmp = path.with_suffix(path.suffix + '.tmp')
    tmp.write_text(json.dumps(obj, indent=2) + '\n', encoding='utf-8')
    tmp.replace(path)


def get_openrouter_key() -> str:
    env_key = os.environ.get('OPENROUTER_API_KEY', '').strip()
    if env_key:
        return env_key
    for svc, acct in [
        ('openrouter', 'api-key'),
    ]:
        for cmd in (
            ['security', 'find-generic-password', '-s', svc, '-a', acct, '-w'],
            ['security', 'find-generic-password', '-s', svc, '-w'],
        ):
            p = subprocess.run(cmd, capture_output=True, text=True)
            if p.returncode == 0 and p.stdout.strip():
                return p.stdout.strip()
    raise RuntimeError('OpenRouter API key not found in OPENROUTER_API_KEY or macOS Keychain')


def make_session() -> requests.Session:
    s = requests.Session()
    s.headers.update({'Authorization': 'Bearer ' + get_openrouter_key()})
    return s


def generation_cost(s: requests.Session, gid: str | None):
    if not gid:
        return None
    r = s.get(API + '/generation', params={'id': gid}, timeout=30)
    if r.ok:
        d = r.json()
        safe_id = re.sub(r'[^a-zA-Z0-9_-]', '_', gid)
        write_json(SCRATCH / f'{safe_id}.generation.json', d)
        return d.get('data', {}).get('total_cost')
    return None


def probe_duration(path: pathlib.Path) -> float:
    out = subprocess.check_output(
        [
            FFPROBE,
            '-v',
            'error',
            '-show_entries',
            'format=duration',
            '-of',
            'default=noprint_wrappers=1:nokey=1',
            str(path),
        ],
        text=True,
    ).strip()
    return float(out)


def synthesize_narration(s: requests.Session) -> None:
    wav_path = SCRATCH / 'narration.wav'
    receipt_path = SCRATCH / 'narration.receipt.json'
    text = (ROOT / 'narration.txt').read_text(encoding='utf-8').strip()
    script_hash = sha256_bytes(text.encode('utf-8'))

    if wav_path.exists() and receipt_path.exists():
        prev = json.loads(receipt_path.read_text(encoding='utf-8'))
        if prev.get('script_sha256') == script_hash:
            print(
                f'Narration already generated ({prev["duration"]:.2f}s, cost={prev.get("cost_usd")})',
                flush=True,
            )
            return

    style = (
        'Narrate in warm, cultured, unhurried British English, like a thoughtful evening companion and craft '
        'documentary host. Fluent connected sentences at a relaxed cadence around 150 words per minute, with '
        'natural breathing pauses between paragraphs. Gentle warmth and wry affection when describing the Shy, '
        'Insistent, and Zombie Butler personalities; calm clarity for schedules, accessibility, and local privacy; '
        'and a soothing, inviting close. Explain with charm rather than hype. Read every word of the input '
        'verbatim with no extra words and no spoken directions.'
    )
    payload = {
        'model': 'google/gemini-3.8-flash-tts',
        'input': text,
        'voice': 'Charon',
        'response_format': 'pcm',
        'provider': {
            'options': {
                'google-ai-studio': {
                    'speech_metadata': {'style': style},
                }
            }
        },
    }
    print('Requesting narration synthesis from google/gemini-3.8-flash-tts (voice Charon)...', flush=True)
    r = s.post(API + '/audio/speech', json=payload, timeout=(30, 600))
    if not r.ok:
        raise RuntimeError(f'TTS HTTP {r.status_code}: {r.text[:800]}')

    ct = r.headers.get('content-type', '')
    gid = r.headers.get('x-generation-id')
    if 'pcm' not in ct.lower():
        raise RuntimeError(f'Expected PCM audio response, received content-type: {ct}')

    rate_m = re.search(r'rate=(\d+)', ct)
    ch_m = re.search(r'channels=(\d+)', ct)
    rate = int(rate_m.group(1)) if rate_m else 24000
    channels = int(ch_m.group(1)) if ch_m else 1

    (SCRATCH / 'narration.raw').write_bytes(r.content)
    with wave.open(str(wav_path), 'wb') as w:
        w.setnchannels(channels)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(r.content)

    dur = len(r.content) / (rate * channels * 2)
    cost = generation_cost(s, gid)
    receipt = {
        'model': payload['model'],
        'voice': payload['voice'],
        'content_type': ct,
        'generation_id': gid,
        'cost_usd': cost,
        'raw_sha256': sha256_bytes(r.content),
        'wav_sha256': sha256_bytes(wav_path.read_bytes()),
        'format': 'signed 16-bit little-endian PCM',
        'rate': rate,
        'channels': channels,
        'duration': dur,
        'script_sha256': script_hash,
        'style': style,
    }
    write_json(receipt_path, receipt)
    print(f'Narration generated: {dur:.2f}s ({len(r.content)} bytes, cost={cost})', flush=True)


def synthesize_music(s: requests.Session) -> None:
    mp3_path = SCRATCH / 'music.mp3'
    receipt_path = SCRATCH / 'music.receipt.json'
    if mp3_path.exists() and receipt_path.exists() and mp3_path.stat().st_size > 10000:
        dur = probe_duration(mp3_path)
        print(f'Instrumental score already generated ({dur:.2f}s)', flush=True)
        return

    prompt = (
        'Compose a continuous three-minute instrumental nocturnal chamber score for a charming, calm macOS '
        'evening companion app called Beddy Butler. '
        'Instrumental only: absolutely no vocals, no singing, no humming, no spoken words, no choir. '
        'Warm intimate felt piano, delicate celesta and music-box starlight chimes, playful pizzicato cello '
        'and muted chamber strings, and a very gentle brushed pulse at 82 BPM. '
        'Deep midnight blue starlight mood with a touch of classic British drawing-room warmth and whimsy. '
        'Gentle welcoming opening, lightly playful middle section, serene reassuring accessibility passage, '
        'and a peaceful luminous lullaby resolution ending on a warm soft major piano chord. '
        'Keep the midrange open and airy so a warm British voiceover remains effortlessly clear. '
        'No heavy drums, no trailer booms, no loud brass. Instrumental music only.'
    )
    payload = {
        'model': 'google/lyria-3-pro-preview',
        'messages': [{'role': 'user', 'content': prompt}],
        'modalities': ['text', 'audio'],
        'audio': {'format': 'mp3'},
        'stream': True,
    }
    print('Requesting instrumental score from google/lyria-3-pro-preview...', flush=True)
    r = s.post(API + '/chat/completions', json=payload, stream=True, timeout=(30, 600))
    if not r.ok:
        raise RuntimeError(f'Music HTTP {r.status_code}: {r.text[:800]}')

    chunks = []
    usage = None
    gid = None
    for line in r.iter_lines():
        if not line.startswith(b'data: '):
            continue
        if line == b'data: [DONE]':
            break
        d = json.loads(line[6:])
        gid = d.get('id', gid)
        usage = d.get('usage', usage)
        if d.get('error'):
            raise RuntimeError(json.dumps(d['error']))
        for ch in d.get('choices', []):
            audio = ch.get('delta', {}).get('audio', {})
            b64 = audio.get('data')
            if b64:
                chunks.append(base64.b64decode(b64))

    raw = b''.join(chunks)
    if not raw:
        raise RuntimeError('No music audio bytes received from Lyria')
    mp3_path.write_bytes(raw)
    dur = probe_duration(mp3_path)
    cost = usage.get('cost') if isinstance(usage, dict) else generation_cost(s, gid)
    write_json(
        receipt_path,
        {
            'model': payload['model'],
            'generation_id': gid,
            'usage': usage,
            'cost_usd': cost,
            'bytes': len(raw),
            'duration': dur,
            'sha256': sha256_bytes(raw),
            'prompt': prompt,
        },
    )
    print(f'Instrumental score generated: {dur:.2f}s ({len(raw)} bytes, cost={cost})', flush=True)


def run_ffmpeg(args: list[str]) -> str:
    p = subprocess.run([FFMPEG, '-hide_banner', '-nostdin', '-nostats', *args], capture_output=True, text=True)
    if p.returncode != 0:
        raise RuntimeError(p.stderr)
    return p.stderr


def normalize_track(source: pathlib.Path, output: pathlib.Path, pre: str, target_i: float, target_tp: float, samples: int):
    spec = f'I={target_i}:TP={target_tp}:LRA=8'
    log = run_ffmpeg(['-i', str(source), '-af', f'{pre},loudnorm={spec}:print_format=json', '-f', 'null', '-'])
    stats = json.JSONDecoder().raw_decode(log[log.rfind('{'):])[0]
    params = ':'.join(
        f'{k}={stats[v]}'
        for k, v in [
            ('measured_I', 'input_i'),
            ('measured_TP', 'input_tp'),
            ('measured_LRA', 'input_lra'),
            ('measured_thresh', 'input_thresh'),
            ('offset', 'target_offset'),
        ]
    )
    filters = (
        f'{pre},loudnorm={spec}:{params}:linear=true,'
        f'aresample={RATE},apad=whole_len={samples},atrim=end_sample={samples},asetpts=N/SR/TB'
    )
    run_ffmpeg(['-y', '-i', str(source), '-af', filters, '-ar', str(RATE), '-ac', '2', '-c:a', 'pcm_s24le', str(output)])
    return stats


def mix_audio() -> None:
    narr_wav = SCRATCH / 'narration.wav'
    music_mp3 = SCRATCH / 'music.mp3'
    narr_dur = probe_duration(narr_wav)
    music_dur = probe_duration(music_mp3)

    raw_total = NARRATION_OFFSET_S + narr_dur + OUTRO_TAIL_S
    total_frames = int(round(raw_total * 30.0))
    total_dur = total_frames / 30.0
    total_samples = int(round(total_dur * RATE))
    narr_samples = int(round((narr_dur + 0.5) * RATE))
    offset_samples = int(round(NARRATION_OFFSET_S * RATE))

    bed_wav = SCRATCH / 'music-bed.wav'
    fade_out_start = max(0.0, total_dur - 3.2)
    if music_dur >= total_dur + 0.5:
        run_ffmpeg([
            '-y', '-i', str(music_mp3),
            '-af', (
                f'aresample={RATE},atrim=duration={total_dur:.4f},'
                f'afade=t=in:st=0:d=1.4,afade=t=out:st={fade_out_start:.4f}:d=3.2,asetpts=N/SR/TB'
            ),
            '-ar', str(RATE), '-ac', '2', '-c:a', 'pcm_s24le', str(bed_wav),
        ])
    else:
        xfade = min(6.0, music_dur * 0.2)
        run_ffmpeg([
            '-y', '-i', str(music_mp3), '-i', str(music_mp3),
            '-filter_complex',
            f'[0:a][1:a]acrossfade=d={xfade:.2f}:c1=tri:c2=tri,'
            f'aresample={RATE},atrim=duration={total_dur:.4f},'
            f'afade=t=in:st=0:d=1.4,afade=t=out:st={fade_out_start:.4f}:d=3.2,asetpts=N/SR/TB[out]',
            '-map', '[out]', '-ar', str(RATE), '-ac', '2', '-c:a', 'pcm_s24le', str(bed_wav),
        ])

    voice_stats = normalize_track(
        narr_wav,
        SCRATCH / 'normalized-voice.wav',
        f'aresample={RATE},pan=stereo|c0=c0|c1=c0',
        -17.0,
        -2.0,
        narr_samples,
    )
    bed_stats = normalize_track(
        bed_wav,
        SCRATCH / 'normalized-music.wav',
        'equalizer=f=1800:t=o:w=2:g=-3',
        -28.5,
        -7.0,
        total_samples,
    )

    final_wav = SCRATCH / 'final-audio.wav'
    fc = (
        f'[0:a]adelay={offset_samples}S|{offset_samples}S,apad=whole_len={total_samples},'
        f'atrim=end_sample={total_samples},asetpts=N/SR/TB,asplit=2[v][key];'
        '[1:a][key]sidechaincompress=threshold=0.025:ratio=6:attack=60:release=900:makeup=1[duck];'
        f'[v][duck]amix=inputs=2:duration=longest:normalize=0,'
        f'alimiter=limit=0.891:level=false:latency=true,'
        f'apad=whole_len={total_samples},atrim=end_sample={total_samples},asetpts=N/SR/TB[out]'
    )
    run_ffmpeg([
        '-y',
        '-i', str(SCRATCH / 'normalized-voice.wav'),
        '-i', str(SCRATCH / 'normalized-music.wav'),
        '-filter_complex', fc,
        '-map', '[out]', '-ar', str(RATE), '-ac', '2', '-c:a', 'pcm_s24le', str(final_wav),
    ])

    meas_log = run_ffmpeg(['-i', str(final_wav), '-af', 'loudnorm=I=-16:TP=-1.5:LRA=8:print_format=json', '-f', 'null', '-'])
    final_loudness = json.JSONDecoder().raw_decode(meas_log[meas_log.rfind('{'):])[0]

    manifest = {
        'duration': total_dur,
        'total_frames_30fps': total_frames,
        'samples': total_samples,
        'sample_rate': RATE,
        'narration_duration': narr_dur,
        'music_source_duration': music_dur,
        'narration_offset_seconds': NARRATION_OFFSET_S,
        'narration_offset_samples': offset_samples,
        'voice_normalization': voice_stats,
        'music_normalization': bed_stats,
        'final_loudness': final_loudness,
        'sha256': {
            n: sha256_bytes((SCRATCH / n).read_bytes())
            for n in ['narration.wav', 'music.mp3', 'music-bed.wav', 'normalized-voice.wav', 'normalized-music.wav', 'final-audio.wav']
        },
    }
    write_json(SCRATCH / 'audio-mix-manifest.json', manifest)
    write_json(ROOT / 'audio-mix-manifest.json', manifest)
    print(
        f'Mixed final-audio.wav: {total_dur:.3f}s ({total_frames} frames @ 30fps), '
        f'I={final_loudness["input_i"]} LUFS, TP={final_loudness["input_tp"]} dBTP',
        flush=True,
    )


def format_vtt_ts(sec: float) -> str:
    sec = max(0.0, sec)
    ms = int(round(sec * 1000))
    h = ms // 3600000
    m = (ms % 3600000) // 60000
    s = (ms % 60000) // 1000
    rem = ms % 1000
    return f'{h:02d}:{m:02d}:{s:02d}.{rem:03d}'


def align_and_build_vtt(s: requests.Session) -> None:
    asr_path = SCRATCH / 'narration-asr.json'
    narr_wav = SCRATCH / 'narration.wav'
    narr_mp3 = SCRATCH / 'narration-for-asr.mp3'

    mix_manifest = json.loads((SCRATCH / 'audio-mix-manifest.json').read_text(encoding='utf-8'))
    narr_hash = mix_manifest['sha256']['narration.wav']
    use_cached = False
    if asr_path.exists():
        d_prev = json.loads(asr_path.read_text(encoding='utf-8'))
        if d_prev.get('_narration_wav_sha256') == narr_hash:
            d = d_prev
            use_cached = True
            print(f'Using cached ASR alignment ({len(d.get("words", []))} words)', flush=True)

    if not use_cached:
        if s is None:
            s = make_session()
        run_ffmpeg(['-y', '-i', str(narr_wav), '-ar', '24000', '-ac', '1', '-b:a', '96k', str(narr_mp3)])
        raw = narr_mp3.read_bytes()
        payload = {
            'model': 'openai/whisper-1',
            'input_audio': {
                'data': base64.b64encode(raw).decode('ascii'),
                'format': 'mp3',
            },
            'language': 'en',
            'response_format': 'verbose_json',
            'timestamp_granularities': ['word', 'segment'],
        }
        print('Running measured word-level ASR alignment via openai/whisper-1...', flush=True)
        r = s.post(API + '/audio/transcriptions', json=payload, timeout=(30, 300))
        if not r.ok:
            raise RuntimeError(f'ASR HTTP {r.status_code}: {r.text[:800]}')
        d = r.json()
        d['_narration_wav_sha256'] = narr_hash
        write_json(asr_path, d)
        gid = r.headers.get('x-generation-id')
        cost = (d.get('usage') or {}).get('cost') or generation_cost(s, gid)
        print(f'ASR aligned {len(d.get("words", []))} words (cost={cost})', flush=True)

    words = d.get('words', [])
    if not words:
        raise RuntimeError('No measured word timings returned by ASR')

    offset = float(mix_manifest['narration_offset_seconds'])
    total_dur = float(mix_manifest['duration'])

    def norm_tok(w: str) -> str:
        s_w = re.sub(r'[^a-z0-9]+', '', w.lower())
        if s_w == 'betty':
            return 'beddy'
        if s_w == 'bettybutlercom':
            return 'beddybutlercom'
        if s_w == 'center':
            return 'centre'
        return s_w

    asr_words = [
        {
            'word': w['word'].strip(),
            'norm': norm_tok(w['word']),
            'start': float(w['start']) + offset,
            'end': float(w['end']) + offset,
        }
        for w in words
        if w.get('word', '').strip()
    ]

    # Reconcile approved script tokens (wording + punctuation authority) onto measured Whisper word timestamps (timing authority).
    script_text = (ROOT / 'narration.txt').read_text(encoding='utf-8').strip()
    paragraphs = [p.strip() for p in re.split(r'\n\s*\n', script_text) if p.strip()]

    script_tokens = []
    for p_idx, para in enumerate(paragraphs):
        for tok in para.split():
            # Split hyphenated words only for alignment matching while keeping display text intact
            script_tokens.append({'display': tok, 'norm': norm_tok(tok), 'para': p_idx})

    # Expand multi-word numeric/hyphen equivalents for clean sequence matching
    asr_norms = [w['norm'] for w in asr_words]
    scr_norms = [t['norm'] for t in script_tokens]
    matcher = difflib.SequenceMatcher(None, scr_norms, asr_norms, autojunk=False)

    aligned = []
    for tag, i1, i2, j1, j2 in matcher.get_opcodes():
        if tag == 'equal':
            for k in range(i2 - i1):
                st = script_tokens[i1 + k]
                aw = asr_words[j1 + k]
                aligned.append({
                    'word': st['display'],
                    'para': st['para'],
                    'start': aw['start'],
                    'end': aw['end'],
                })
        elif tag == 'replace':
            span_start = asr_words[j1]['start']
            span_end = asr_words[j2 - 1]['end']
            n_scr = i2 - i1
            for k in range(n_scr):
                st = script_tokens[i1 + k]
                a = span_start + (span_end - span_start) * (k / n_scr)
                b = span_start + (span_end - span_start) * ((k + 1) / n_scr)
                aligned.append({
                    'word': st['display'],
                    'para': st['para'],
                    'start': a,
                    'end': b,
                })
        elif tag == 'delete':
            # Script tokens missing a 1:1 ASR token (e.g., hyphenated or compound word): borrow adjacent timestamp
            prev_t = aligned[-1]['end'] if aligned else (asr_words[0]['start'] if asr_words else offset)
            next_t = asr_words[j1]['start'] if j1 < len(asr_words) else prev_t + 0.18
            n_scr = i2 - i1
            for k in range(n_scr):
                st = script_tokens[i1 + k]
                a = prev_t + (next_t - prev_t) * (k / n_scr)
                b = prev_t + (next_t - prev_t) * ((k + 1) / n_scr)
                aligned.append({
                    'word': st['display'],
                    'para': st['para'],
                    'start': a,
                    'end': max(a + 0.05, b),
                })

    chapter_ids = [
        '01-opening',
        '02-tonight',
        '03-personalities',
        '04-schedules',
        '05-freedom',
        '06-accessibility',
        '07-privacy',
        '08-closing',
    ]
    assert len(paragraphs) == len(chapter_ids), f'Expected {len(chapter_ids)} paragraphs, got {len(paragraphs)}'

    para_bounds = []
    for p_idx in range(len(paragraphs)):
        p_toks = [x for x in aligned if x['para'] == p_idx]
        para_bounds.append((p_toks[0]['start'], p_toks[-1]['end']))

    chapters = []
    for p_idx, cid in enumerate(chapter_ids):
        if p_idx == 0:
            t_start = 0.0
        else:
            prev_end = para_bounds[p_idx - 1][1]
            cur_start = para_bounds[p_idx][0]
            t_start = round((prev_end + cur_start) * 0.5, 3)
        chapters.append({
            'id': cid,
            'start': t_start,
            'speech_start': round(para_bounds[p_idx][0], 3),
            'speech_end': round(para_bounds[p_idx][1], 3),
        })
    for i in range(len(chapters)):
        chapters[i]['end'] = round(chapters[i + 1]['start'] if i + 1 < len(chapters) else total_dur, 3)

    write_json(SCRATCH / 'chapters.json', {'duration': total_dur, 'total_frames': mix_manifest['total_frames_30fps'], 'chapters': chapters})
    write_json(ROOT / 'chapters.json', {'duration': total_dur, 'total_frames': mix_manifest['total_frames_30fps'], 'chapters': chapters})

    # Load mono/stereo 16-bit PCM narration waveform to refine Whisper 0-ms cue onsets and leading silence valleys.
    narr_samples = None
    narr_sr = 24000
    narr_ch = 1
    if narr_wav.exists():
        with wave.open(str(narr_wav), 'rb') as wf:
            narr_sr = wf.getframerate()
            narr_ch = wf.getnchannels()
            if wf.getsampwidth() == 2:
                raw_pcm = wf.readframes(wf.getnframes())
                narr_samples = struct.unpack(f'<{len(raw_pcm) // 2}h', raw_pcm)

    def narr_rms_db(t_video_s: float, win: float = 0.02) -> float:
        if narr_samples is None:
            return -99.0
        t_narr = t_video_s - offset
        i0 = max(0, int(t_narr * narr_sr) * narr_ch)
        i1 = min(len(narr_samples), int((t_narr + win) * narr_sr) * narr_ch)
        if i1 <= i0:
            return -99.0
        s2 = sum(x * x for x in narr_samples[i0:i1]) / (i1 - i0)
        return 10.0 * math.log10(s2 / (32768.0 ** 2) + 1e-12)

    def refine_cue_onset(w0: dict, prev_speech_end: float) -> float:
        start_t = w0['start']
        if narr_samples is None:
            return start_t
        # Whisper sometimes collapses a cue-leading word to a 0-ms timestamp at the word's end.
        # Walk backwards across voiced energy (tolerating <= 80ms stop-consonant dip) to locate speech onset.
        if (w0['end'] - w0['start']) < 0.01:
            t_min = max(prev_speech_end + 0.06, start_t - 0.65)
            t = start_t
            earliest = start_t
            silent_run = 0
            while t > t_min:
                t -= 0.01
                if narr_rms_db(t, 0.02) >= -38.0:
                    earliest = t
                    silent_run = 0
                else:
                    silent_run += 1
                    if silent_run >= 9:
                        break
            return earliest
        # Conversely, Whisper can attach a preceding pause onto a long cue-leading word.
        # If there is a clear silence valley (>= 100ms below -40 dBFS) after start_t, advance to voice onset.
        if (w0['end'] - w0['start']) >= 0.35:
            t = start_t
            limit = w0['end'] - 0.10
            valley_steps = 0
            while t < limit:
                db = narr_rms_db(t, 0.02)
                if db < -40.0:
                    valley_steps += 1
                elif valley_steps >= 10:
                    return t
                else:
                    valley_steps = 0
                t += 0.01
        return start_t

    def wrap_two_lines(text_out: str) -> str:
        if len(text_out) <= 42:
            return text_out
        mid = len(text_out) // 2
        spaces = [m.start() for m in re.finditer(r' ', text_out)]
        valid = [p for p in spaces if p <= 42 and (len(text_out) - p - 1) <= 42]
        candidates = valid or spaces
        if not candidates:
            return text_out
        phrase_starters = ('in ', 'for ', 'with ', 'and ', 'or ', 'so ', 'from ', 'until ', 'without ', 'offering ')
        dangling_ends = {'a', 'an', 'the', 'to', 'of', 'in', 'for', 'from', 'with', 'and', 'or', 'your', 'you', 'menu'}

        def score(pos: int) -> float:
            pen = float(abs(pos - mid))
            left, right = text_out[:pos], text_out[pos + 1:]
            if left.endswith((',', ';', ':')):
                pen -= 8.0
            if right.lower().startswith(phrase_starters):
                pen -= 7.5
            if left.split()[-1].lower() in dangling_ends:
                pen += 8.0
            if '-' in left.split()[-1]:  # one-night / adjustment
                pen += 8.0
            if len(left) < 12:
                pen += 8.0
            return pen

        split_at = min(candidates, key=score)
        return text_out[:split_at] + '\n' + text_out[split_at + 1:]

    # Group aligned words into balanced 2-line captions (<= 42 chars/line, breaking cleanly on paragraph/sentence/clause/pause boundaries)
    groups = []
    cur = []
    for idx, w in enumerate(aligned):
        cur.append(w)
        joined = ' '.join(x['word'] for x in cur)
        next_w = aligned[idx + 1] if idx + 1 < len(aligned) else None
        next_gap = (next_w['start'] - w['end']) if next_w else 9.9
        para_break = (next_w is None) or (next_w['para'] != w['para'])
        ends_sentence = bool(re.search(r'[.?!:]$', w['word']))
        ends_clause = bool(re.search(r'[,;]$', w['word'])) and len(joined) >= 34
        too_long = len(joined) >= 68 or (w['end'] - cur[0]['start']) >= 4.4
        if para_break or ends_sentence or ends_clause or next_gap >= 0.45 or too_long:
            groups.append(cur)
            cur = []

    # Merge fragments too brief to read (< 1.25s and <= 3 words, e.g. breath-split list items) within the same paragraph.
    merged_groups = []
    gi = 0
    while gi < len(groups):
        g = groups[gi]
        txt = ' '.join(x['word'] for x in g)
        dur = (g[-1]['end'] + 0.14) - (g[0]['start'] - 0.04)
        if dur < 1.25 and len(g) <= 3:
            ends_sent = bool(re.search(r'[.?!:]$', g[-1]['word']))
            if (
                ends_sent
                and merged_groups
                and merged_groups[-1][-1]['para'] == g[0]['para']
                and not re.search(r'[.?!:]$', merged_groups[-1][-1]['word'])
                and len(' '.join(x['word'] for x in merged_groups[-1]) + ' ' + txt) <= 72
            ):
                merged_groups[-1] = merged_groups[-1] + g
                gi += 1
                continue
            if (
                not ends_sent
                and gi + 1 < len(groups)
                and groups[gi + 1][0]['para'] == g[-1]['para']
                and len(txt + ' ' + ' '.join(x['word'] for x in groups[gi + 1])) <= 72
            ):
                groups[gi + 1] = g + groups[gi + 1]
                gi += 1
                continue
        merged_groups.append(g)
        gi += 1

    cues = []
    for ci, g in enumerate(merged_groups):
        prev_speech_end = merged_groups[ci - 1][-1]['end'] if ci > 0 else 0.0
        onset = refine_cue_onset(g[0], prev_speech_end)
        # The narration script stays as spoken; captions match the page's typography.
        joined = ' '.join(x['word'] for x in g).replace("'", '’').replace('menu-bar', 'menu bar')
        cues.append({
            'start': max(0.0, round(onset - 0.04, 3)),
            'end': min(total_dur - 0.05, round(g[-1]['end'] + 0.14, 3)),
            'text': wrap_two_lines(joined),
        })

    # Within a scene, hold each caption until the next, so that it neither blinks nor leaves before it can be read.
    for i in range(len(cues) - 1):
        same_scene = merged_groups[i][-1]['para'] == merged_groups[i + 1][0]['para']
        if same_scene or cues[i]['end'] > cues[i + 1]['start'] - 0.02:
            cues[i]['end'] = max(cues[i]['start'] + 0.25, round(cues[i + 1]['start'] - 0.02, 3))

    # The score is all there is to hear before the first words.
    cues.insert(0, {'start': 0.2, 'end': round(cues[0]['start'] - 0.02, 3), 'text': '[Soft music]'})

    vtt_lines = ['WEBVTT', '']
    for i, c in enumerate(cues, 1):
        vtt_lines.append(str(i))
        vtt_lines.append(f"{format_vtt_ts(c['start'])} --> {format_vtt_ts(c['end'])}")
        vtt_lines.append(c['text'])
        vtt_lines.append('')

    vtt_content = '\n'.join(vtt_lines)
    vtt_pub = REPO / 'Website' / 'assets' / 'beddy-butler-explainer.vtt'
    vtt_pub.write_text(vtt_content, encoding='utf-8')

    receipt = {
        'audio_analyzed': narr_wav.name,
        'narration_wav_sha256': mix_manifest['sha256']['narration.wav'],
        'final_audio_wav_sha256': mix_manifest['sha256']['final-audio.wav'],
        'narration_offset_seconds': offset,
        'duration_seconds': total_dur,
        'asr_model': 'openai/whisper-1',
        'measured_word_count': len(asr_words),
        'aligned_script_tokens': len(aligned),
        'cue_count': len(cues),
        'vtt_path': 'Website/assets/beddy-butler-explainer.vtt',
        'vtt_sha256': sha256_bytes(vtt_content.encode('utf-8')),
        'chapters': chapters,
        'raw_asr_transcript_text': d.get('text', ''),
    }
    write_json(ROOT / 'captions-receipt.json', receipt)
    print(f'Wrote {vtt_pub} ({len(cues)} cues, {len(asr_words)} measured words -> {len(aligned)} script tokens)', flush=True)
    print('Chapters:', json.dumps(chapters, indent=2), flush=True)


def main():
    global SCRATCH
    ap = argparse.ArgumentParser()
    ap.add_argument('step', choices=['all', 'narration', 'music', 'mix', 'align'])
    ap.add_argument('--scratch', default='')
    args = ap.parse_args()
    if args.scratch:
        SCRATCH = pathlib.Path(args.scratch)
    SCRATCH.mkdir(parents=True, exist_ok=True)
    s = make_session() if args.step in ('all', 'narration', 'music') else None
    if args.step in ('all', 'narration'):
        synthesize_narration(s)
    if args.step in ('all', 'music'):
        synthesize_music(s)
    if args.step in ('all', 'mix'):
        mix_audio()
    if args.step in ('all', 'align'):
        align_and_build_vtt(s)


if __name__ == '__main__':
    main()
