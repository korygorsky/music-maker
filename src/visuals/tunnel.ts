// The projected visual: flying down a glowing pink tunnel. Rings rush past and pulse on the kick,
// every note played launches a block down the lane, and the color shifts with the music's energy.
import * as THREE from "three";
import { EffectComposer } from "three/addons/postprocessing/EffectComposer.js";
import { OutputPass } from "three/addons/postprocessing/OutputPass.js";
import { RenderPass } from "three/addons/postprocessing/RenderPass.js";
import { UnrealBloomPass } from "three/addons/postprocessing/UnrealBloomPass.js";
import type { PlayedNote } from "../audio/engine";
import { familyOf, type Role } from "../song/schema";

const ROLE_COLORS: Record<Role, number> = {
  chords: 0xa8ffe0,
  keys: 0xfff3a8,
  pad: 0xd6c8ff,
  bass: 0x7fe8ff,
  arp: 0xc9d4ff,
  lead: 0xffb36b,
  vocal: 0xffd2f0,
  drums: 0xffffff,
  perc: 0xfff0c0,
};

const RING_COUNT = 22;
const RING_GAP = 7;
const FAR = -RING_COUNT * RING_GAP;
const BLOCKS = 260;
const LANE_Y = -1.55;
const SPAWN_Z = -5; // where note blocks appear: far enough down the lane not to fill the lens

interface Block {
  mesh: THREE.Mesh<THREE.BoxGeometry, THREE.MeshBasicMaterial>;
  alive: boolean;
  speed: number;
}

interface Drifter {
  object: THREE.Object3D;
  spin: THREE.Vector3;
}

export class Tunnel {
  private readonly renderer: THREE.WebGLRenderer;
  private readonly scene = new THREE.Scene();
  private readonly camera = new THREE.PerspectiveCamera(72, 1, 0.1, 400);
  private readonly composer: EffectComposer;
  private readonly bloom: UnrealBloomPass;
  private readonly background: THREE.ShaderMaterial;
  private readonly rings: THREE.Mesh<THREE.RingGeometry, THREE.MeshBasicMaterial>[] = [];
  private readonly halo: THREE.Mesh<THREE.RingGeometry, THREE.MeshBasicMaterial>;
  private readonly blocks: Block[] = [];
  private readonly drifters: Drifter[] = [];
  private readonly sparks: THREE.Points;
  private readonly sparkVelocity: Float32Array;
  private readonly clock = new THREE.Clock();
  private nextBlock = 0;
  private nextSpark = 0;
  private kick = 0;
  private energy = 0;
  private bpm = 120;
  private running = false;

  constructor(private readonly canvas: HTMLCanvasElement) {
    this.renderer = new THREE.WebGLRenderer({ canvas, antialias: true, powerPreference: "high-performance" });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
    this.camera.position.set(0, 0.2, 2);

    this.background = new THREE.ShaderMaterial({
      depthTest: false,
      depthWrite: false,
      uniforms: { uTime: { value: 0 }, uEnergy: { value: 0 }, uKick: { value: 0 }, uAspect: { value: 1 } },
      vertexShader: `varying vec2 vUv; void main() { vUv = uv; gl_Position = vec4(position.xy, 0.9999, 1.0); }`,
      fragmentShader: `
        varying vec2 vUv;
        uniform float uTime, uEnergy, uKick, uAspect;
        float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
        float noise(vec2 p) {
          vec2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
          return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
        }
        void main() {
          vec2 p = (vUv - vec2(0.5, 0.56)) * vec2(uAspect, 1.0);
          float r = length(p);
          float clouds = noise(p * 2.5 + vec2(uTime * 0.05, -uTime * 0.03)) * 0.6 + noise(p * 6.0 - uTime * 0.08) * 0.4;
          vec3 hot = vec3(1.0, 0.22, 0.48);
          vec3 magenta = vec3(0.82, 0.14, 0.74);
          vec3 violet = vec3(0.33, 0.09, 0.66);
          float shift = 0.5 + 0.5 * sin(uTime * 0.07) + uEnergy * 0.3;
          vec3 col = mix(mix(hot, magenta, clamp(shift, 0.0, 1.0)), violet, smoothstep(0.1, 1.1, r + clouds * 0.25));
          col += vec3(1.0, 0.8, 0.95) * (0.16 + uKick * 0.2) * exp(-r * 8.0);
          col *= 0.42 + 0.3 * clouds + uEnergy * 0.2;
          gl_FragColor = vec4(col, 1.0);
        }`,
    });
    const bg = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), this.background);
    bg.frustumCulled = false;
    bg.renderOrder = -1;
    this.scene.add(bg);

    for (let i = 0; i < RING_COUNT; i++) {
      const ring = new THREE.Mesh(
        new THREE.RingGeometry(5.6, i % 3 === 0 ? 5.75 : 5.66, 128),
        new THREE.MeshBasicMaterial({ color: 0xffffff, transparent: true, blending: THREE.AdditiveBlending, depthWrite: false }),
      );
      ring.position.set(0, 0.6, -i * RING_GAP);
      this.scene.add(ring);
      this.rings.push(ring);
    }
    this.halo = new THREE.Mesh(
      new THREE.RingGeometry(9.6, 9.9, 160),
      new THREE.MeshBasicMaterial({ color: 0xffffff, transparent: true, opacity: 0.8, blending: THREE.AdditiveBlending, depthWrite: false }),
    );
    this.halo.position.set(0, 0.6, -6);
    this.scene.add(this.halo);

    this.scene.add(this.makeLane());

    const blockGeo = new THREE.BoxGeometry(0.62, 0.14, 0.62);
    for (let i = 0; i < BLOCKS; i++) {
      const mesh = new THREE.Mesh(blockGeo, new THREE.MeshBasicMaterial({ color: 0xa8ffe0 }));
      mesh.visible = false;
      this.scene.add(mesh);
      this.blocks.push({ mesh, alive: false, speed: 0 });
    }

    for (let i = 0; i < 7; i++) this.drifters.push(this.makeDrifter(i));

    const sparkCount = 400;
    const positions = new Float32Array(sparkCount * 3).fill(-999);
    this.sparkVelocity = new Float32Array(sparkCount * 3);
    const geo = new THREE.BufferGeometry();
    geo.setAttribute("position", new THREE.BufferAttribute(positions, 3));
    this.sparks = new THREE.Points(
      geo,
      new THREE.PointsMaterial({ color: 0xfff4fb, size: 0.05, transparent: true, opacity: 0.8, blending: THREE.AdditiveBlending, depthWrite: false }),
    );
    this.scene.add(this.sparks);

    this.composer = new EffectComposer(this.renderer);
    this.composer.addPass(new RenderPass(this.scene, this.camera));
    this.bloom = new UnrealBloomPass(new THREE.Vector2(512, 512), 0.7, 0.5, 0.82);
    this.composer.addPass(this.bloom);
    this.composer.addPass(new OutputPass());

    this.resize();
    window.addEventListener("resize", () => this.resize());
  }

  start() {
    if (this.running) return;
    this.running = true;
    this.clock.start();
    this.renderer.setAnimationLoop(() => this.frame());
  }

  setTempo(bpm: number) {
    this.bpm = bpm;
  }

  /** 0-1 loudness from the master analyser. */
  setEnergy(energy: number) {
    this.energy += (energy - this.energy) * 0.15;
  }

  note(n: PlayedNote) {
    if (n.kind === "hit") {
      // The kick pulses the rings; snares and claps throw a few sparks; hats and shakers would just fog the tunnel.
      if (n.hit === "kick") this.kick = Math.max(this.kick, 0.6 + n.velocity * 0.4);
      else if (n.hit === "snare" || n.hit === "clap") this.spark(3, n.velocity);
      else if (n.hit === "perc" && n.velocity > 0.85) this.spark(1, n.velocity);
      return;
    }
    const family = familyOf(n.role);
    const color = ROLE_COLORS[n.role];
    // Chords show their two lowest notes; one block per note is enough to read the harmony moving.
    const midis = n.midis.slice(0, family === "harmony" ? 2 : 1);
    // Arps and sung lines float above the lane; everything else rides on it.
    const floating = family === "arp" || family === "melody";
    for (const midi of midis) {
      const block = this.blocks[this.nextBlock];
      this.nextBlock = (this.nextBlock + 1) % BLOCKS;
      // Lay pitch across the lane: low notes left, high notes right.
      const x = (((midi - 30) / 60) * 2 - 1) * 2.4;
      const y = floating ? LANE_Y + 0.6 + ((midi % 24) / 24) * 1.8 : LANE_Y + 0.08;
      block.mesh.position.set(THREE.MathUtils.clamp(x, -2.6, 2.6), y, SPAWN_Z);
      block.mesh.material.color.setHex(color);
      const stretch = Math.min(3, 0.6 + n.duration * 1.6);
      block.mesh.scale.set(floating ? 0.45 : 1, 1, stretch);
      block.mesh.material.color.multiplyScalar(0.55 + n.velocity * 0.35);
      block.mesh.visible = true;
      block.alive = true;
      block.speed = 14 + (this.bpm - 120) * 0.08;
    }
  }

  private frame() {
    const dt = Math.min(0.05, this.clock.getDelta());
    const t = this.clock.elapsedTime;
    const travel = (this.bpm / 60) * RING_GAP * 0.5 * dt;
    this.kick *= Math.exp(-dt * 6);

    this.background.uniforms.uTime.value = t;
    this.background.uniforms.uEnergy.value = this.energy;
    this.background.uniforms.uKick.value = this.kick;

    for (const ring of this.rings) {
      ring.position.z += travel;
      if (ring.position.z > 2) ring.position.z += FAR;
      const depth = THREE.MathUtils.clamp(-ring.position.z / -FAR, 0, 1);
      ring.material.opacity = (1 - depth) * (0.35 + this.kick * 0.5) * (depth < 0.04 ? depth / 0.04 : 1);
      const s = 1 + this.kick * 0.06 * (1 - depth);
      ring.scale.set(s, s, 1);
    }
    const hs = 1 + this.kick * 0.04;
    this.halo.scale.set(hs, hs, 1);
    this.halo.material.opacity = 0.5 + this.kick * 0.5;

    for (const b of this.blocks) {
      if (!b.alive) continue;
      b.mesh.position.z -= b.speed * dt;
      const depth = (SPAWN_Z - b.mesh.position.z) / 85;
      if (depth > 0.6) b.mesh.scale.multiplyScalar(0.97);
      if (depth > 1) {
        b.alive = false;
        b.mesh.visible = false;
      }
    }

    for (const d of this.drifters) {
      d.object.position.z += travel * 0.6;
      d.object.rotation.x += d.spin.x * dt;
      d.object.rotation.y += d.spin.y * dt;
      d.object.rotation.z += d.spin.z * dt;
      if (d.object.position.z > -1.5) this.placeDrifter(d.object, FAR * 0.8);
    }

    const pos = this.sparks.geometry.getAttribute("position") as THREE.BufferAttribute;
    for (let i = 0; i < pos.count; i++) {
      if (pos.getY(i) < -900) continue;
      pos.setXYZ(
        i,
        pos.getX(i) + this.sparkVelocity[i * 3] * dt,
        pos.getY(i) + this.sparkVelocity[i * 3 + 1] * dt,
        pos.getZ(i) + this.sparkVelocity[i * 3 + 2] * dt,
      );
      this.sparkVelocity[i * 3 + 1] -= 1.5 * dt;
      if (pos.getZ(i) < -60) pos.setY(i, -999);
    }
    pos.needsUpdate = true;

    this.camera.position.x = Math.sin(t * 0.21) * 0.25;
    this.camera.position.y = 0.2 + Math.sin(t * 0.17) * 0.12;
    this.camera.rotation.z = Math.sin(t * 0.13) * 0.03;
    this.camera.lookAt(0, 0.35, -60);

    this.bloom.strength = 0.55 + this.energy * 0.4 + this.kick * 0.25;
    this.composer.render(dt);
  }

  private spark(count: number, velocity: number) {
    const pos = this.sparks.geometry.getAttribute("position") as THREE.BufferAttribute;
    for (let k = 0; k < count; k++) {
      const i = this.nextSpark;
      this.nextSpark = (this.nextSpark + 1) % pos.count;
      const side = Math.random() < 0.5 ? -1 : 1;
      pos.setXYZ(i, side * (2.4 + Math.random() * 1.5), -0.5 + Math.random() * 2.5, -6 - Math.random() * 4);
      this.sparkVelocity[i * 3] = side * Math.random() * 0.6;
      this.sparkVelocity[i * 3 + 1] = 0.5 + Math.random() * velocity;
      this.sparkVelocity[i * 3 + 2] = -6 - Math.random() * 6;
    }
  }

  private makeLane(): THREE.Mesh {
    const lane = new THREE.Mesh(
      new THREE.PlaneGeometry(6, 140, 1, 1),
      new THREE.ShaderMaterial({
        transparent: true,
        depthWrite: false,
        blending: THREE.AdditiveBlending,
        uniforms: {},
        vertexShader: `varying vec2 vUv; void main() { vUv = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0); }`,
        fragmentShader: `
          varying vec2 vUv;
          void main() {
            float across = abs(vUv.x - 0.5) * 2.0;
            float body = smoothstep(1.0, 0.55, across);
            float edge = smoothstep(0.08, 0.0, abs(across - 0.92)) * 0.8;
            float center = smoothstep(0.05, 0.0, across) * 0.5;
            // Bright near the camera, fading into the distance (uv.y = 1 is the far end).
            float fade = pow(1.0 - vUv.y, 2.2) * smoothstep(0.0, 0.04, vUv.y);
            gl_FragColor = vec4(vec3(1.0, 0.93, 0.97), (body * 0.22 + edge * 0.7 + center * 0.35) * fade);
          }`,
      }),
    );
    lane.rotation.x = -Math.PI / 2;
    lane.position.set(0, LANE_Y, -68);
    return lane;
  }

  private makeDrifter(i: number): Drifter {
    let object: THREE.Object3D;
    if (i % 2 === 0) {
      // Stepped "staircase" blocks, like the ones floating past in the video.
      const group = new THREE.Group();
      const mat = new THREE.MeshBasicMaterial({ color: i % 4 === 0 ? 0xff5a4e : 0xff8a5c, transparent: true, opacity: 0.85 });
      for (let s = 0; s < 4; s++) {
        const step = new THREE.Mesh(new THREE.BoxGeometry(1.4 - s * 0.25, 0.28, 0.9), mat);
        step.position.set(s * 0.12, s * 0.3, 0);
        group.add(step);
      }
      object = group;
    } else {
      // A dot with a thin ring around it.
      const group = new THREE.Group();
      group.add(new THREE.Mesh(new THREE.CircleGeometry(0.06, 16), new THREE.MeshBasicMaterial({ color: 0xffffff })));
      group.add(
        new THREE.Mesh(
          new THREE.RingGeometry(0.32, 0.345, 48),
          new THREE.MeshBasicMaterial({ color: 0xffffff, transparent: true, opacity: 0.7, side: THREE.DoubleSide }),
        ),
      );
      object = group;
    }
    this.placeDrifter(object, -Math.random() * -FAR);
    this.scene.add(object);
    const still = i % 2 === 1;
    return { object, spin: still ? new THREE.Vector3() : new THREE.Vector3(Math.random() * 0.4, Math.random() * 0.6, Math.random() * 0.3) };
  }

  private placeDrifter(object: THREE.Object3D, z: number) {
    const angle = Math.random() * Math.PI * 2;
    const radius = 3 + Math.random() * 2.2;
    object.position.set(Math.cos(angle) * radius, 0.6 + Math.sin(angle) * radius * 0.8, z);
  }

  private resize() {
    const w = this.canvas.clientWidth || window.innerWidth;
    const h = this.canvas.clientHeight || window.innerHeight;
    this.renderer.setSize(w, h, false);
    this.composer.setSize(w, h);
    this.camera.aspect = w / h;
    this.camera.updateProjectionMatrix();
    this.background.uniforms.uAspect.value = w / h;
  }
}
