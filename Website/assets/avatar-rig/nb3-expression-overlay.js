/**
 * Opt-in NB3 4-frame expression cutout overlay + Shy foreground-glove compositor
 * layered cleanly on top of `mesh-renderer.js` without mutating baseline rest mattes.
 *
 * Guarantees:
 * - Halts immediately on `prefers-reduced-motion: reduce`, `motionEnabled === false`,
 *   or `intensity <= 0`, locking to exact frame 0 (`rest`) static pose.
 * - Detects and declines software WebGL rasterisers identically to `mesh-renderer.js`.
 * - Steps expression frames purely via `u_uvOffset` / `u_uvScale` uniforms (no UV re-uploads).
 * - Preserves and restores `mesh-renderer.js` WebGL program, buffer, attribute, and texture
 *   bindings around every draw pass, rendering Shy's separated foreground glove last (`z=3`)
 *   above both `behind_glove_patch` (`z=1`) and `expression_strip` (`z=2`).
 */

export const EXPRESSION_FRAMES = Object.freeze([
  'rest',
  'half_blink',
  'closed_blink',
  'nudge',
]);

export const MAXIMUM_TEXTURE_HEIGHT = 384;

const SOFTWARE_RASTERISER_RE = /swiftshader|llvmpipe|softpipe|software|basic render/i;

const DEFAULT_BLINK_CYCLES = Object.freeze({
  shy: { period: 4.2, blinkDuration: 0.22 },
  insistent: { period: 3.4, blinkDuration: 0.18 },
  zombie: { period: 5.6, blinkDuration: 0.30 },
});

const IDENTITY_AFFINE = Object.freeze({ c: 1, s: 0, x: 0, y: 0, angle: 0 });

/**
 * Mirrors `mesh-renderer.js` software-rasteriser check so VMs, remote desktops,
 * and blocklisted GPUs fall back cleanly to static artwork.
 */
export function isSoftwareRasteriser(gl) {
  if (!gl || typeof gl.getParameter !== 'function') return true;
  const info = typeof gl.getExtension === 'function'
    ? gl.getExtension('WEBGL_debug_renderer_info')
    : null;
  const rendererName = String(
    gl.getParameter(info ? info.UNMASKED_RENDERER_WEBGL : gl.RENDERER) || ''
  );
  return SOFTWARE_RASTERISER_RE.test(rendererName);
}

/**
 * Query `prefers-reduced-motion: reduce` safely across browser and headless environments.
 */
export function prefersReducedMotion(env = globalThis) {
  if (!env || typeof env.matchMedia !== 'function') return false;
  const mql = env.matchMedia('(prefers-reduced-motion: reduce)');
  return Boolean(mql && mql.matches);
}

/**
 * Resolve the active expression frame (`rest`, `half_blink`, `closed_blink`, `nudge`).
 * Returns exact frame 0 (`rest`) whenever reduced-motion or static rest mode is active.
 */
export function evaluateExpressionStep(elapsedSeconds, options = {}) {
  const {
    personality = 'insistent',
    motionEnabled = true,
    reducedMotion = false,
    intensity = 1,
    nudgeActive = false,
  } = options;

  if (!motionEnabled || reducedMotion || !(intensity > 0)) {
    return { frameName: 'rest', frameIndex: 0, halted: true };
  }

  if (nudgeActive) {
    return { frameName: 'nudge', frameIndex: 3, halted: false };
  }

  const timing = DEFAULT_BLINK_CYCLES[personality] || DEFAULT_BLINK_CYCLES.insistent;
  const t = Math.max(0, Number.isFinite(elapsedSeconds) ? elapsedSeconds : 0);
  const local = t % timing.period;
  // Offset the blink away from t=0 so initial mount begins in crisp rest pose.
  const blinkStart = timing.period * 0.62;
  const delta = local - blinkStart;

  if (delta < 0 || delta > timing.blinkDuration) {
    return { frameName: 'rest', frameIndex: 0, halted: false };
  }

  const progress = delta / timing.blinkDuration;
  if (progress < 0.28 || progress > 0.72) {
    return { frameName: 'half_blink', frameIndex: 1, halted: false };
  }
  return { frameName: 'closed_blink', frameIndex: 2, halted: false };
}

/**
 * Resolve WebGL top-left UV offset & scale for a frame from `nb3_expression_atlas.py` JSON.
 */
export function resolveFrameUV(personalityMeta, frameKeyOrIndex = 0) {
  const frameName = typeof frameKeyOrIndex === 'number'
    ? (EXPRESSION_FRAMES[frameKeyOrIndex] || 'rest')
    : frameKeyOrIndex;

  const frames = personalityMeta?.frames;
  const frame = frames?.[frameName] || frames?.rest;
  if (frame?.uvTopLeft) {
    const { uOffset, vOffset, uScale, vScale, u0, v0, u1, v1 } = frame.uvTopLeft;
    return {
      frameName: frames?.[frameName] ? frameName : 'rest',
      frameIndex: typeof frame.index === 'number' ? frame.index : 0,
      uOffset: uOffset ?? u0 ?? 0,
      vOffset: vOffset ?? v0 ?? 0,
      uScale: uScale ?? ((u1 ?? 0.25) - (u0 ?? 0)),
      vScale: vScale ?? ((v1 ?? 1) - (v0 ?? 0)),
    };
  }

  // Fallback 4x1 horizontal strip geometry
  const columns = Math.max(1, Number(personalityMeta?.columns) || 4);
  const idx = Math.max(0, EXPRESSION_FRAMES.indexOf(frameName));
  const step = 1 / columns;
  return {
    frameName: idx >= 0 ? EXPRESSION_FRAMES[idx] : 'rest',
    frameIndex: idx,
    uOffset: (idx % columns) * step,
    vOffset: 0,
    uScale: step,
    vScale: 1,
  };
}

/**
 * Apply a 2D rigid/skinning transform `{c, s, x, y}` from `rig.js` (`pose()`) to `[px, py]`.
 */
export function transformArtworkPoint(transform, px, py) {
  const m = transform || IDENTITY_AFFINE;
  return [
    m.c * px - m.s * py + m.x,
    m.s * px + m.c * py + m.y,
  ];
}

/**
 * Blend multiple joint transforms evenly or by weights for Shy's foreground glove quad,
 * defaulting to primary wrist joint `bindJointIndices[0]` (index 4) when rigid-bound.
 */
function resolveLayerTransform(jointTransforms, bindJointIndices, fallbackIndex = 16) {
  if (!Array.isArray(jointTransforms) || jointTransforms.length === 0) {
    return IDENTITY_AFFINE;
  }
  const indices = Array.isArray(bindJointIndices) && bindJointIndices.length > 0
    ? bindJointIndices
    : [fallbackIndex];

  let c = 0;
  let s = 0;
  let x = 0;
  let y = 0;
  let count = 0;
  for (const idx of indices) {
    const m = jointTransforms[idx];
    if (m) {
      c += m.c;
      s += m.s;
      x += m.x;
      y += m.y;
      count += 1;
    }
  }
  if (count === 0) return jointTransforms[fallbackIndex] || IDENTITY_AFFINE;
  return { c: c / count, s: s / count, x: x / count, y: y / count };
}

function buildDeformedQuadPositions(sourceBox, transform, outArray) {
  const [x0, y0, x1, y1] = sourceBox;
  const corners = [
    [x0, y0],
    [x1, y0],
    [x0, y1],
    [x1, y1],
  ];
  for (let i = 0; i < 4; i += 1) {
    const [wx, wy] = transformArtworkPoint(transform, corners[i][0], corners[i][1]);
    outArray[i * 2] = wx;
    outArray[i * 2 + 1] = wy;
  }
  return outArray;
}

/**
 * Fetch and parse the combined `nb3-expression-atlas.json` manifest.
 */
export async function loadExpressionAtlasManifest(manifestUrl, fetchImpl = globalThis.fetch) {
  if (typeof fetchImpl !== 'function') {
    throw new Error('fetch implementation required to load expression atlas manifest');
  }
  const response = await fetchImpl(manifestUrl);
  if (!response.ok) {
    throw new Error(`Failed to load expression atlas manifest (${response.status})`);
  }
  return response.json();
}

function loadImageElement(src, ImageCtor = globalThis.Image) {
  return new Promise((resolve, reject) => {
    const img = new ImageCtor();
    img.decoding = 'async';
    img.onload = () => resolve(img);
    img.onerror = () => reject(new Error(`Could not load expression texture: ${src}`));
    img.src = src;
  });
}

function snapshotWebGLState(gl) {
  const prevProgram = gl.getParameter(gl.CURRENT_PROGRAM);
  const prevTexture = gl.getParameter(gl.TEXTURE_BINDING_2D);
  const prevArrayBuffer = gl.getParameter(gl.ARRAY_BUFFER_BINDING);
  const prevElementBuffer = gl.getParameter(gl.ELEMENT_ARRAY_BUFFER_BINDING);
  const attribs = [];
  for (let loc = 0; loc < 2; loc += 1) {
    attribs.push({
      loc,
      enabled: Boolean(gl.getVertexAttrib(loc, gl.VERTEX_ATTRIB_ARRAY_ENABLED)),
      buffer: gl.getVertexAttrib(loc, gl.VERTEX_ATTRIB_ARRAY_BUFFER_BINDING),
      size: gl.getVertexAttrib(loc, gl.VERTEX_ATTRIB_ARRAY_SIZE),
      type: gl.getVertexAttrib(loc, gl.VERTEX_ATTRIB_ARRAY_TYPE),
      normalized: Boolean(gl.getVertexAttrib(loc, gl.VERTEX_ATTRIB_ARRAY_NORMALIZED)),
      stride: gl.getVertexAttrib(loc, gl.VERTEX_ATTRIB_ARRAY_STRIDE),
    });
  }
  return { prevProgram, prevTexture, prevArrayBuffer, prevElementBuffer, attribs };
}

function restoreWebGLState(gl, snapshot) {
  gl.useProgram(snapshot.prevProgram);
  gl.bindTexture(gl.TEXTURE_2D, snapshot.prevTexture);
  for (const attr of snapshot.attribs) {
    if (attr.enabled && attr.buffer) {
      gl.bindBuffer(gl.ARRAY_BUFFER, attr.buffer);
      gl.enableVertexAttribArray(attr.loc);
      gl.vertexAttribPointer(
        attr.loc,
        attr.size || 2,
        attr.type || gl.FLOAT,
        attr.normalized,
        attr.stride || 0,
        0
      );
    } else if (!attr.enabled) {
      gl.disableVertexAttribArray(attr.loc);
    }
  }
  gl.bindBuffer(gl.ARRAY_BUFFER, snapshot.prevArrayBuffer);
  gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, snapshot.prevElementBuffer);
}

/**
 * Create an opt-in expression + Shy foreground-glove overlay bound to an existing
 * `createMeshRenderer(...)` instance.
 *
 * Returns `null` cleanly if `baseRenderer` is absent (e.g. software rasteriser fallback)
 * or if the underlying WebGL context is a software rasteriser.
 */
export function createExpressionOverlay({
  baseRenderer,
  personalityMeta,
  textures,
  width,
  height,
  env = globalThis,
} = {}) {
  if (!baseRenderer || !baseRenderer.surface || !personalityMeta || !textures?.strip) {
    return null;
  }

  const stripHeight = Number(textures.strip.naturalHeight || textures.strip.height || 0);
  if (stripHeight > MAXIMUM_TEXTURE_HEIGHT) {
    throw new Error(
      `Expression strip height (${stripHeight}) exceeds maximumTextureHeight (${MAXIMUM_TEXTURE_HEIGHT})`
    );
  }

  const gl = baseRenderer.surface.getContext('webgl');
  if (!gl || isSoftwareRasteriser(gl)) {
    return null;
  }

  const canvasW = Number(width || personalityMeta.canvasSize?.[0] || baseRenderer.surface.width);
  const canvasH = Number(height || personalityMeta.canvasSize?.[1] || baseRenderer.surface.height);

  const compile = (type, source) => {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
      const log = gl.getShaderInfoLog(shader);
      gl.deleteShader(shader);
      throw new Error(log || 'Expression overlay shader compile error');
    }
    return shader;
  };

  const snapshot = snapshotWebGLState(gl);
  const vs = compile(
    gl.VERTEX_SHADER,
    `attribute vec2 position;
     attribute vec2 uv;
     uniform vec2 u_uvOffset;
     uniform vec2 u_uvScale;
     varying vec2 v_tex;
     void main() {
       v_tex = uv * u_uvScale + u_uvOffset;
       gl_Position = vec4(
         position.x / ${canvasW.toFixed(1)} * 2.0 - 1.0,
         1.0 - position.y / ${canvasH.toFixed(1)} * 2.0,
         0.0,
         1.0
       );
     }`
  );
  const fs = compile(
    gl.FRAGMENT_SHADER,
    `precision mediump float;
     varying vec2 v_tex;
     uniform sampler2D u_texture;
     void main() {
       gl_FragColor = texture2D(u_texture, v_tex);
     }`
  );

  const program = gl.createProgram();
  gl.attachShader(program, vs);
  gl.attachShader(program, fs);
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
    const log = gl.getProgramInfoLog(program);
    restoreWebGLState(gl, snapshot);
    throw new Error(log || 'Expression overlay program link error');
  }

  const posLoc = gl.getAttribLocation(program, 'position');
  const uvLoc = gl.getAttribLocation(program, 'uv');
  const uvOffsetLoc = gl.getUniformLocation(program, 'u_uvOffset');
  const uvScaleLoc = gl.getUniformLocation(program, 'u_uvScale');
  const samplerLoc = gl.getUniformLocation(program, 'u_texture');

  const quadPositionBuffer = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, quadPositionBuffer);
  const quadScratch = new Float32Array(8);
  gl.bufferData(gl.ARRAY_BUFFER, quadScratch, gl.DYNAMIC_DRAW);

  const quadUVBuffer = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, quadUVBuffer);
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 1, 0, 0, 1, 1, 1]), gl.STATIC_DRAW);

  const quadIndexBuffer = gl.createBuffer();
  gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, quadIndexBuffer);
  gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, new Uint16Array([0, 1, 3, 0, 3, 2]), gl.STATIC_DRAW);

  const uploadTexture = (img) => {
    if (!img) return null;
    const h = Number(img.naturalHeight || img.height || 0);
    if (h > MAXIMUM_TEXTURE_HEIGHT) {
      throw new Error(`Overlay layer height (${h}) exceeds ${MAXIMUM_TEXTURE_HEIGHT}`);
    }
    const tex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, img);
    return tex;
  };

  const stripTexture = uploadTexture(textures.strip);
  const behindGloveTexture = uploadTexture(textures.behindGlovePatch || null);
  const foregroundGloveTexture = uploadTexture(textures.foregroundGlove || null);
  restoreWebGLState(gl, snapshot);

  let reducedMotion = prefersReducedMotion(env);
  let lastState = { frameName: 'rest', frameIndex: 0, halted: reducedMotion, drawPasses: [] };

  const mql = env && typeof env.matchMedia === 'function'
    ? env.matchMedia('(prefers-reduced-motion: reduce)')
    : null;
  const onMotionPreferenceChange = (event) => {
    reducedMotion = Boolean(event.matches);
    if (reducedMotion) {
      lastState = { frameName: 'rest', frameIndex: 0, halted: true, drawPasses: [] };
    }
  };
  if (mql && typeof mql.addEventListener === 'function') {
    mql.addEventListener('change', onMotionPreferenceChange);
  }

  function drawQuadPass(texture, sourceBox, transform, uOffset, vOffset, uScale, vScale) {
    buildDeformedQuadPositions(sourceBox, transform, quadScratch);
    gl.bindBuffer(gl.ARRAY_BUFFER, quadPositionBuffer);
    gl.bufferSubData(gl.ARRAY_BUFFER, 0, quadScratch);
    gl.enableVertexAttribArray(posLoc);
    gl.vertexAttribPointer(posLoc, 2, gl.FLOAT, false, 0, 0);

    gl.bindBuffer(gl.ARRAY_BUFFER, quadUVBuffer);
    gl.enableVertexAttribArray(uvLoc);
    gl.vertexAttribPointer(uvLoc, 2, gl.FLOAT, false, 0, 0);

    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, quadIndexBuffer);
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.uniform2f(uvOffsetLoc, uOffset, vOffset);
    gl.uniform2f(uvScaleLoc, uScale, vScale);
    gl.drawElements(gl.TRIANGLES, 6, gl.UNSIGNED_SHORT, 0);
  }

  /**
   * Composite the base mesh and opt-in expression / Shy foreground-glove layers.
   * When reduced motion or static rest (`intensity === 0` / `!motionEnabled`) is active,
   * halts overlay stepping at exact frame 0 (`rest`) and leaves the base static rest pose
   * untouched so rest-pose pixels remain identical to baseline.
   */
  function draw(warpedFlat, jointTransforms, elapsedSeconds = 0, options = {}) {
    baseRenderer.draw(warpedFlat);

    const motionEnabled = options.motionEnabled !== false;
    const intensity = Number.isFinite(options.intensity) ? options.intensity : 1;
    const step = evaluateExpressionStep(elapsedSeconds, {
      personality: personalityMeta.personality,
      motionEnabled,
      reducedMotion,
      intensity,
      nudgeActive: Boolean(options.nudgeActive),
    });

    if (step.halted) {
      lastState = { ...step, drawPasses: ['base_mesh'] };
      return lastState;
    }

    const uv = resolveFrameUV(personalityMeta, step.frameName);
    const headIdx = Number.isInteger(personalityMeta.headJointIndex)
      ? personalityMeta.headJointIndex
      : 16;
    const headTransform = Array.isArray(jointTransforms) && jointTransforms[headIdx]
      ? jointTransforms[headIdx]
      : IDENTITY_AFFINE;

    const passState = snapshotWebGLState(gl);
    const drawPasses = ['base_mesh'];
    try {
      gl.useProgram(program);
      gl.activeTexture(gl.TEXTURE0);
      gl.uniform1i(samplerLoc, 0);
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);

      const shyLayers = personalityMeta.shyLayers;

      // zOrder 1 (Shy only): inpainted behind-glove cheek/collar patch
      if (shyLayers?.behindGlovePatch && behindGloveTexture) {
        const patchTransform = resolveLayerTransform(
          jointTransforms,
          shyLayers.behindGlovePatch.bindJointIndices,
          headIdx
        );
        drawQuadPass(
          behindGloveTexture,
          shyLayers.behindGlovePatch.sourceBox,
          patchTransform,
          0,
          0,
          1,
          1
        );
        drawPasses.push('behind_glove_patch');
      }

      // zOrder 2 (or 1 for insistent/zombie): 4-frame UV-stepped expression strip
      drawQuadPass(
        stripTexture,
        personalityMeta.faceSourceBox,
        headTransform,
        uv.uOffset,
        uv.vOffset,
        uv.uScale,
        uv.vScale
      );
      drawPasses.push('expression_strip');

      // zOrder 3 (Shy only): separated foreground glove drawn strictly on top
      if (shyLayers?.foregroundGlove && foregroundGloveTexture) {
        const gloveIndices = shyLayers.foregroundGlove.bindJointIndices;
        const wristPrimary = Array.isArray(gloveIndices) && gloveIndices.length > 0
          ? [gloveIndices[0]]
          : [4];
        const gloveTransform = resolveLayerTransform(jointTransforms, wristPrimary, 4);
        drawQuadPass(
          foregroundGloveTexture,
          shyLayers.foregroundGlove.sourceBox,
          gloveTransform,
          0,
          0,
          1,
          1
        );
        drawPasses.push('foreground_glove');
      }
    } finally {
      restoreWebGLState(gl, passState);
    }

    lastState = { ...step, uv, drawPasses };
    return lastState;
  }

  function dispose() {
    if (mql && typeof mql.removeEventListener === 'function') {
      mql.removeEventListener('change', onMotionPreferenceChange);
    }
    const cleanState = snapshotWebGLState(gl);
    gl.deleteBuffer(quadPositionBuffer);
    gl.deleteBuffer(quadUVBuffer);
    gl.deleteBuffer(quadIndexBuffer);
    if (stripTexture) gl.deleteTexture(stripTexture);
    if (behindGloveTexture) gl.deleteTexture(behindGloveTexture);
    if (foregroundGloveTexture) gl.deleteTexture(foregroundGloveTexture);
    gl.deleteProgram(program);
    gl.deleteShader(vs);
    gl.deleteShader(fs);
    restoreWebGLState(gl, cleanState);
  }

  return {
    surface: baseRenderer.surface,
    direct: baseRenderer.direct,
    draw,
    dispose,
    getState: () => lastState,
    isReducedMotion: () => reducedMotion,
  };
}

/**
 * Convenience loader that fetches a personality's strip (and Shy glove textures when
 * configured in metadata) and initializes `createExpressionOverlay`.
 */
export async function loadAndCreateExpressionOverlay({
  baseRenderer,
  manifest,
  personality,
  assetBaseUrl = '.',
  ImageCtor = globalThis.Image,
  env = globalThis,
} = {}) {
  if (!baseRenderer || !manifest?.personalities?.[personality]) {
    return null;
  }
  const personalityMeta = manifest.personalities[personality];
  const base = assetBaseUrl.replace(/\/+$/, '');
  const strip = await loadImageElement(`${base}/${personalityMeta.stripImage}`, ImageCtor);

  let behindGlovePatch = null;
  let foregroundGlove = null;
  if (personalityMeta.shyLayers) {
    if (personalityMeta.shyLayers.behindGlovePatch?.image) {
      behindGlovePatch = await loadImageElement(
        `${base}/${personalityMeta.shyLayers.behindGlovePatch.image}`,
        ImageCtor
      );
    }
    if (personalityMeta.shyLayers.foregroundGlove?.image) {
      foregroundGlove = await loadImageElement(
        `${base}/${personalityMeta.shyLayers.foregroundGlove.image}`,
        ImageCtor
      );
    }
  }

  return createExpressionOverlay({
    baseRenderer,
    personalityMeta,
    textures: { strip, behindGlovePatch, foregroundGlove },
    env,
  });
}

// Production portraits sample the lids inside the body mesh, not on a second
// floating quad. The workbench above remains available for raw atlas inspection.
export async function loadPortrait(personality, records, fragment) {
  const spec = records[personality];
  if (!spec || !fragment) throw Error('No registered portrait');
  const [strip, maps] = await Promise.all([spec.strip, spec.map].map(file =>
    loadImageElement('expression-atlas/' + file)));
  for (const [image, size] of [[strip, spec.size], [maps, spec.mapSize]]) {
    if (image.naturalWidth !== size[0] || image.naturalHeight !== size[1] || size[1] > MAXIMUM_TEXTURE_HEIGHT)
      throw Error('Portrait registration mismatch');
  }
  return { strip, maps, fragment, step: createPerformance(personality) };
}

// Port of AI Guardian's _v7_step_blink and _v3d_living_dynamics. One non-wrapping,
// visible-time clock per actor. Speech can accent a look without pinning the lids.
export function createPerformance(personality) {
  const role = ['shy', 'insistent', 'zombie'].indexOf(personality);
  const seed = ([...personality].reduce((sum, c) => sum + c.charCodeAt(0), 0) % 97) * .13;
  let remaining = 1.65 + (seed * 13.7) % 1.95, lastBucket, previousBreath = 0;
  let blinking = -1, amplitude = 1, voice = 0, x = 0, y = 0, vx = 0, vy = 0;
  let speechTime = 0, grin = 0;
  const act = new Float32Array(4), pose = new Float32Array(4), zombie = new Float32Array(2);
  return (time, delta, speaking, intensity) => {
    const dt = Math.max(0, Math.min(.05, delta)), t = time + seed * 1.73205;
    const phase = t * 1.16 + .32 * Math.sin(t * .39) + .21 * Math.sin(t * .17);
    const breath = .76 * Math.sin(phase) + .12 * Math.sin(2 * phase) + .12 * Math.sin(t * .31);
    const bucket = Math.floor(t * .36 + .22 * Math.sin(t * .19 + seed));
    const hash = Math.sin(bucket * 23.17 + seed * 41.3) * 43758.5453;
    const u = hash - Math.floor(hash);
    const shifted = lastBucket !== undefined && lastBucket !== bucket;
    const inhale = breath > .42 && previousBreath <= .42;
    lastBucket = bucket;
    previousBreath = breath;
    const [close, hold, open, interval] = role === 0 ? [.082, .038, .175, 4.4]
      : role === 1 ? [.058, .018, .125, 4.7] : [.068, .026, .146, speaking ? 3.85 : 3.35];
    const duration = close + hold + open;
    let lid = 0;
    if (blinking >= 0) {
      blinking += dt;
      const p = Math.max(0, Math.min(1, blinking / close, (duration - blinking) / open));
      lid = amplitude * p * p * (3 - 2 * p);
      if (blinking >= duration) blinking = -1;
    } else {
      remaining -= dt;
      if (remaining <= 0 || (shifted && remaining < 2.4 && u < .56) || (inhale && remaining < 2.2 && u < .48)) {
        amplitude = remaining > 0 && !shifted ? .88 : 1;
        blinking = 0;
        remaining = shifted && u < .08 ? .34 + u * 1.2 : interval + u * 2.15 - .65;
      }
    }
    if (role === 2) {
      speechTime = speaking ? (speechTime + dt) % 3.2 : 0;
      const smiling = speaking && speechTime < .7;
      grin = Math.min(1, Math.max(0, grin + (smiling ? 8 : -8) * dt));
      zombie.set([lid, grin * grin * (3 - 2 * grin)]);
    }
    voice += ((speaking ? 1 : 0) - voice) * (1 - Math.exp(-dt * 12));
    const accent = voice * (.50 + .35 * Math.sin(t * 2.4) + .15 * Math.sin(t * 3.9 + .7));
    const listen = .62 + .38 * voice;
    const tx = (.28 * Math.sin(t * .26 + .5) + .10 * Math.sin(t * .53)) * listen;
    const ty = (.17 * breath + .16 * accent) * listen;
    vx += ((tx - x) * 16 - vx * 8.2) * dt;
    vy += ((ty - y) * 16 - vy * 8.2) * dt;
    x += vx * dt;
    y += vy * dt;
    act.set([lid, voice, breath, accent]);
    pose.set([x, y, intensity, role]);
    return { act, pose, zombie };
  };
}
