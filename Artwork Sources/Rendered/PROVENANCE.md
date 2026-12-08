# Painted artwork masters

These are the working render masters for the local painted candidate. The original 4K character and icon artwork is retained unchanged. No artwork in this directory is shipped directly.

The three character masters were fitted to the original rest meshes. The shipped PNG/WebP alphas, dimensions and canvas placement match the existing rig textures exactly. The animation code and baked motion datasets are unchanged.

## Shy

- Source: `Artwork Sources/Characters/shy-2026-4k.png`, SHA-256 `a7ba0da30f495111157fb329d388163f245084ea021f1815a01107d0e2515525`.
- Approved painted study: SHA-256 `be064f68e282b6b3f40c08eb8b572ec3c02cf480c6a90b526ca555a9776b397e`. The registration adapts the painted color channels to the original rig matte.
- Registered master: `shy-paint-registered.png`, SHA-256 `ca8a0e37ec4879c2a3ada4fd1169b0edb2f7b2d11bdf800aa7de378ba053da44`.

## Insistent

- Source: `Artwork Sources/Characters/insistent-2026-4k.png`, SHA-256 `d07db96b93f46ad4408afa7dc8b4951b03997ba85501c1e88f5add181ca57ae8`.
- Approved painted study: SHA-256 `f21730f040063eab113d81ebd3be86a8c50f73d3443a794d805515941a14593a`. The registration adapts the painted color channels to the original rig matte.
- Registered master: `insistent-paint-registered.png`, SHA-256 `d5f62433df51c42f937bbaea97340208f02b03f1951ba89036cb19fe00676146`.

## Zombie

- Source: `Artwork Sources/Characters/zombie-2026-4k.png`, SHA-256 `7be149bdaa0f36907251e92867073d8fd109aea2003b759f1dce3628a8512933`.
- Approved painted study: SHA-256 `07c90c8002544a004da736b4a29b3416429a8dda96f1651b9fc6292ee0b00397`. The registration adapts the painted color channels to the original rig matte.
- Registered master: `zombie-paint-registered.png`, SHA-256 `9371ddd112abb6867e14b21e418ed911adbc3de351f103f635ec003f45d8c2a4`.

## App icon

- Source: `Artwork Sources/AppIcon/beddy-butler-2026-master-4k.png`.
- Repainted with built-in ImageGen using the approved painted Shy as the finish reference.
- Painted icon master: `beddy-butler-painted-icon.png`, SHA-256 `ebe2c8103c57fb5a24694cca881e28c5dcdbee1859b2851edcc6e4842d40cc0d`.

Run `python3 Tools/prepare_rendered_artwork.py` on macOS to export the app and website renditions. The exporter reads the immutable matte references from commit `941e2b3`.
