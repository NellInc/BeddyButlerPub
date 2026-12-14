// Shared SpriteKit/WebGL fragment body. All registration is in original, top-left rig pixels.
// SpriteKit exposes its uniforms only inside main. WebGL supplies matching aliases.
void main() {
    vec2 uv = portraitUV(v_tex_coord);
    vec4 original = texture2D(u_texture, portraitUV(uv));
    float role = u_pose.w;
    bool shy = role < 0.5;
    bool zombie = role > 1.5;
    vec2 size = vec2(960.0, shy ? 1417.0 : (zombie ? 1301.0 : 1210.0));
    vec2 px = uv * size;
    float strength = u_pose.z;
    float lid = u_act.x;
    float speaking = u_act.y;
    float breath = u_act.z;
    float accent = zombie ? max(u_act.w, u_zombie.y) : u_act.w;

    // AI Guardian's VANCE material basis. The map is premultiplied like the sprite.
    vec4 packedData = texture2D(u_maps, portraitUV(uv * vec2(0.5, 1.0)));
    vec3 surface = packedData.rgb / max(packedData.a, 0.008);
    vec4 d = (surface.b - vec4(0.25, 0.50, 0.74, 0.94)) / vec4(0.14, 0.14, 0.14, 0.11);
    vec4 weights = exp(-d*d);
    weights /= max(dot(weights, vec4(1.0)), 0.001);
    float interior = smoothstep(0.60, 0.98, packedData.a) * smoothstep(0.90, 1.0, original.a);
    float relief = smoothstep(0.18, 0.96, surface.r);
    vec2 offset = u_pose.xy * relief * vec2(4.0, 5.0);

    // AU1/4 brow lift and knit, AU6 cheek raise. Eyes stay in the same UV space
    // as the warped body, even where the neck and head weights blend.
    vec2 left = shy ? vec2(484.0,206.0) : (zombie ? vec2(371.0,184.0) : vec2(457.0,163.0));
    vec2 right = shy ? vec2(523.0,206.0) : vec2(491.0,154.0);
    bool first = zombie || px.x < (left.x+right.x)*0.5;
    vec2 delta = px - (first ? left : right);
    vec2 brow = delta + vec2(0.0, shy ? 45.0 : 23.0);
    float browMask = exp(-dot(brow/vec2(21.0,12.0), brow/vec2(21.0,12.0)));
    vec2 cheek = (delta-vec2(0.0,20.0))/vec2(26.0,17.0);
    vec3 facs = shy ? vec3(0.56,0.46,0.0) : (zombie ? vec3(0.42,0.0,0.73) : vec3(0.0,0.52,0.0));
    offset.y += (facs.x - facs.y*0.45) * 5.0 * browMask * accent;
    offset.x += (first ? -1.0 : 1.0) * 3.0 * facs.y * browMask * accent;
    offset.y += facs.z * 3.0 * exp(-dot(cheek,cheek)) * accent;
    vec4 shifted = texture2D(u_texture, portraitUV(uv + offset * (interior * strength) / size));
    vec3 base = mix(original.rgb, shifted.rgb, smoothstep(0.98,1.0,shifted.a) * interior);

    // The generated heads are NOT interchangeable with the original portraits.
    // Select just the facial lids here. Zombie has ONE eye in his face.
    // The strip also draws a spurious eye behind the stalk: never sample it.
    // Zombie's fourth frame winks. Use it for his mouth only, even during speech.
    float frame = lid > 0.74 ? 2.0 : (lid > 0.12 ? 1.0 : (!zombie && accent > 0.52 ? 3.0 : 0.0));
    vec2 atlasSize = shy ? vec2(200.0,180.0) : (zombie ? vec2(208.0,176.0) : vec2(192.0,160.0));
    vec2 centre;
    if (shy) {
        centre = vec2(first ? 53.0 : 87.0, frame == 0.0 ? 50.0 : 54.0);
    } else if (zombie) {
        centre = vec2(53.0,38.0);
    } else {
        centre = first ? vec2(41.0,44.0) : vec2(78.0,34.0);
    }
    vec2 local = delta + offset * strength;
    vec2 radius = zombie ? vec2(11.0,18.0) : vec2(15.0,16.0);
    if (zombie) local.x -= local.y*0.16;
    vec2 stripUV = (centre + local * (zombie ? vec2(1.0,0.86) : vec2(0.94,0.92))) / atlasSize;
    vec4 eye = texture2D(u_strip, portraitUV(vec2((frame + clamp(stripUV.x,0.0,1.0))*0.25, clamp(stripUV.y,0.0,1.0))));
    float mask = (1.0-smoothstep(0.62,1.0,length(local/radius))) * eye.a;
    // Shy dozes with eyes closed in the painting. Open them only in the animated view.
    // Insistent's painted wink is his accent.
    float eyeMix = (frame == 3.0 && !shy) ? 0.0 : 1.0;
    if (shy && frame == 2.0) eyeMix = 0.0;
    base = mix(base, eye.rgb / max(eye.a,0.01), mask * eyeMix * interior * strength);

    if (zombie) {
        // Work in one 208 x 176 cell. Keep the painted stalk, rim and open pupil.
        vec2 cell = (px + offset * strength) * vec2(1.0, 0.85) - vec2(319.0, 120.0);
        vec2 bulb = (cell - vec2(100.8, 68.5)) / vec2(21.0, 19.0);
        float iris = 1.0 - smoothstep(0.84, 1.0, length(bulb));
        if (iris > 0.0 && u_zombie.x > 0.12) {
            float stalkFrame = u_zombie.x > 0.74 ? 2.0 : 1.0;
            vec2 blinkUV = vec2((stalkFrame + cell.x / 208.0) * 0.25, cell.y / 176.0);
            vec4 blink = texture2D(u_strip, portraitUV(blinkUV));
            base = mix(base, blink.rgb, iris * interior * strength);
        }

        // Follow the curved upper lip, clear the whole open mouth and preserve
        // the nose and chin scar. Align the raised corner to the painted cheek.
        float dx = cell.x - 100.0;
        float lip = 120.0 - dx * (0.51 + 0.0065 * dx);
        float edge = min(min(cell.x - 46.0, 157.0 - cell.x),
                         min(cell.y - lip + 12.0, 174.0 - cell.y));
        if (edge > 0.0 && u_zombie.y > 0.0) {
            float corner = smoothstep(120.0, 149.0, cell.x) * (1.0 - smoothstep(99.0, 140.0, cell.y));
            vec2 grinUV = (cell + vec2(-10.0, 9.0) * corner) / atlasSize;
            vec4 smirk = texture2D(u_strip, portraitUV(vec2(0.75 + grinUV.x * 0.25, grinUV.y)));
            // Lift the jaw from the bottom rather than cross-fading two mouths.
            float close = smoothstep(0.0, 12.0, cell.y - lip + mix(-62.0, 24.0, u_zombie.y));
            base = mix(base, smirk.rgb, smoothstep(0.0, 7.0, edge) * close * interior * strength);
        }
    }

    vec3 n = normalize(texture2D(u_maps, portraitUV(vec2(0.5 + uv.x*0.5, uv.y))).rgb*2.0-1.0+vec3(0.0,0.0,0.05));
    vec3 light = normalize(vec3(-0.42 + 0.28*breath, 0.45 + 0.15*speaking, 1.0));
    float diffuse = dot(n, light) - light.z;
    float sheen = pow(max(0.0,dot(n,normalize(light+vec3(0.0,0.0,1.0)))), 18.0);
    float gain = dot(weights, vec4(0.08,0.055,0.10,0.13));
    vec3 lit = base * (1.0+gain*diffuse) + sheen * dot(weights,vec4(0.003,0.006,0.012,0.024));
    vec3 result = mix(base,lit,interior * strength * (1.0-surface.g));
    gl_FragColor = vec4(clamp(result,0.0,original.a),original.a) * v_color_mix;
}
