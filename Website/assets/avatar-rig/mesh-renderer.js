'use strict';
function createMeshRenderer(width,height,image,vertices,triangles,targetCanvas,portrait=null){
 const direct=Boolean(targetCanvas);
 const surface=targetCanvas||document.createElement('canvas');surface.width=width;surface.height=height;
 const gl=surface.getContext('webgl',{alpha:true,antialias:false,preserveDrawingBuffer:!direct,failIfMajorPerformanceCaveat:true});
 if(!gl)return null;
 // Software rasterisers (VMs, remote desktops, blocklisted GPUs) keep the static artwork instead.
 const info=gl.getExtension('WEBGL_debug_renderer_info');
 if(/swiftshader|llvmpipe|softpipe|software|basic render/i.test(String(gl.getParameter(info?info.UNMASKED_RENDERER_WEBGL:gl.RENDERER))))return null;
 const compile=(type,source)=>{const shader=gl.createShader(type);gl.shaderSource(shader,source);gl.compileShader(shader);if(!gl.getShaderParameter(shader,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(shader));return shader};
 const program=gl.createProgram();
 gl.attachShader(program,compile(gl.VERTEX_SHADER,`attribute vec2 position;attribute vec2 uv;varying vec2 tex;void main(){tex=uv;gl_Position=vec4(position.x/${width.toFixed(1)}*2.0-1.0,1.0-position.y/${height.toFixed(1)}*2.0,0.0,1.0);}`));
 const header = `
   precision highp float;
   varying vec2 tex;
   uniform sampler2D artwork, u_maps, u_strip;
   uniform vec4 u_act, u_pose;
   uniform vec2 u_zombie;
   vec2 portraitUV(vec2 p) { return p; }
   #define u_texture artwork
   #define v_tex_coord tex
   const vec4 v_color_mix = vec4(1.0);
 `;
 const fragment = portrait ? header + portrait.fragment :
   'precision mediump float;varying vec2 tex;uniform sampler2D artwork;void main(){gl_FragColor=texture2D(artwork,tex);}';
 gl.attachShader(program,compile(gl.FRAGMENT_SHADER,fragment));
 gl.linkProgram(program);if(!gl.getProgramParameter(program,gl.LINK_STATUS))throw Error(gl.getProgramInfoLog(program));gl.useProgram(program);
 const setup=(name,data,usage)=>{const buffer=gl.createBuffer();gl.bindBuffer(gl.ARRAY_BUFFER,buffer);gl.bufferData(gl.ARRAY_BUFFER,data,usage);const location=gl.getAttribLocation(program,name);gl.enableVertexAttribArray(location);gl.vertexAttribPointer(location,2,gl.FLOAT,false,0,0);return buffer};
 const positions=new Float32Array(vertices.length*2);
 const positionBuffer=setup('position',positions,gl.DYNAMIC_DRAW);
 setup('uv',new Float32Array(vertices.flatMap(v=>[v.p[0]/width,v.p[1]/height])),gl.STATIC_DRAW);
 const indices=new Uint16Array(triangles.flat());gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,gl.createBuffer());gl.bufferData(gl.ELEMENT_ARRAY_BUFFER,indices,gl.STATIC_DRAW);
 function uploadTexture(unit, name, source) {
   gl.activeTexture(gl.TEXTURE0 + unit);
   gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
   gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
   gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
   gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
   gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
   gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true);
   gl.pixelStorei(gl.UNPACK_COLORSPACE_CONVERSION_WEBGL, name === 'u_maps' ? gl.NONE : gl.BROWSER_DEFAULT_WEBGL);
   gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,source);
   gl.uniform1i(gl.getUniformLocation(program, name), unit);
 }
 uploadTexture(0, 'artwork', image);
 let act, pose, zombie;
 if (portrait) {
   uploadTexture(1, 'u_strip', portrait.strip);
   uploadTexture(2, 'u_maps', portrait.maps);
   act = gl.getUniformLocation(program, 'u_act');
   pose = gl.getUniformLocation(program, 'u_pose');
   zombie = gl.getUniformLocation(program, 'u_zombie');
 }
 if (gl.getError() !== gl.NO_ERROR) throw Error('Butler texture upload failed');
 gl.enable(gl.BLEND);gl.blendFunc(gl.ONE,gl.ONE_MINUS_SRC_ALPHA);gl.clearColor(0,0,0,0);gl.viewport(0,0,width,height);
 return {surface, direct, draw(points, time, delta, speaking, intensity) {
   if (portrait) {
     const frame = portrait.step(time, delta, speaking, intensity);
     gl.uniform4fv(act, frame.act);
     gl.uniform4fv(pose, frame.pose);
     gl.uniform2fv(zombie, frame.zombie);
   }
   const upload = points instanceof Float32Array ? points : positions;
   if (upload === positions) {
     for (let i = 0; i < points.length; i++) {
       positions[2*i] = points[i][0];
       positions[2*i+1] = points[i][1];
     }
   }
   gl.bindBuffer(gl.ARRAY_BUFFER, positionBuffer);
   gl.bufferSubData(gl.ARRAY_BUFFER, 0, upload);
   gl.clear(gl.COLOR_BUFFER_BIT);
   gl.drawElements(gl.TRIANGLES, indices.length, gl.UNSIGNED_SHORT, 0);
 }};
}
