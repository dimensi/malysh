import { createHash } from 'node:crypto';
import { mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import sharp from 'sharp';

const root = fileURLToPath(new URL('../', import.meta.url));
const input = resolve(root, '.cache/apple-bezels');
const output = resolve(root, '.cache/mockups');
const sources = JSON.parse(await readFile(resolve(root, 'assets/apple-bezels.json'), 'utf8'));
const prepared = {};
await mkdir(output, { recursive: true });

function measureAperture(data, width, height, model, displayAlpha) {
  const seed = Math.floor(height / 2) * width + Math.floor(width / 2);
  if (data[seed * 4 + 3] > displayAlpha) {
    throw new Error(`${model}: the official front bezel PNG must have a transparent display.`);
  }

  // Find the enclosed screen independently of the transparency outside the bezel.
  const area = new Uint8Array(width * height);
  const queue = new Uint32Array(area.length);
  let length = 0;
  function visit(pixel) {
    if (area[pixel] || data[pixel * 4 + 3] > displayAlpha) return;
    area[pixel] = 1;
    queue[length++] = pixel;
  }
  visit(seed);

  let left = width;
  let top = height;
  let right = 0;
  let bottom = 0;
  for (let index = 0; index < length; index++) {
    const pixel = queue[index];
    const x = pixel % width;
    const y = Math.floor(pixel / width);
    if (x === 0 || y === 0 || x === width - 1 || y === height - 1) {
      throw new Error(`${model}: the display opens onto the edge of the PNG.`);
    }
    left = Math.min(left, x);
    top = Math.min(top, y);
    right = Math.max(right, x);
    bottom = Math.max(bottom, y);
    visit(pixel - 1);
    visit(pixel + 1);
    visit(pixel - width);
    visit(pixel + width);
  }

  const screen = {
    x: left,
    y: top,
    width: right - left + 1,
    height: bottom - top + 1,
    radius: 0,
  };
  const mask = Buffer.alloc(screen.width * screen.height * 2);
  for (let y = 0; y < screen.height; y++) {
    for (let x = 0; x < screen.width; x++) {
      const offset = (y * screen.width + x) * 2;
      mask[offset] = 255;
      mask[offset + 1] = area[(y + top) * width + x + left] * 255;
    }
  }
  return { screen, mask };
}

for (const [id, device] of Object.entries(sources.devices)) {
  const filename = resolve(input, `${id}.png`);
  const bytes = await readFile(filename).catch((error) => {
    if (error.code !== 'ENOENT') throw error;
    throw new Error(`Missing ${filename}. Copy in the official Apple bezel PNG after the license has been accepted.`);
  });
  const sha256 = createHash('sha256').update(bytes).digest('hex');
  if (sha256 !== device.sha256) {
    throw new Error(`${filename}: expected the exact original PNG at ${device.archivePath} in the Apple disk image.`);
  }
  const image = sharp(bytes);
  const metadata = await image.metadata();
  if (metadata.format !== 'png' || !metadata.hasAlpha) {
    throw new Error(`${filename} must be a PNG with its original transparency.`);
  }
  const { data, info } = await image.toColourspace('srgb').ensureAlpha().raw().toBuffer({ resolveWithObject: true });
  const { screen, mask } = measureAperture(
    data, info.width, info.height, device.model, device.displayAlpha ?? 0,
  );
  const [nativeWidth, nativeHeight] = device.nativeScreen;
  if (Math.abs((screen.width / screen.height) / (nativeWidth / nativeHeight) - 1) > 0.025) {
    throw new Error(`${filename}: display ${screen.width}×${screen.height} does not match ${nativeWidth}×${nativeHeight}.`);
  }

  const prefix = `apple-${id}-${sha256.slice(0, 12)}`;
  const frameFile = `${prefix}-frame.png`;
  const maskFile = `${prefix}-mask.png`;
  await writeFile(resolve(output, frameFile), bytes);
  await sharp(mask, { raw: { width: screen.width, height: screen.height, channels: 2 } })
    .png().toFile(resolve(output, maskFile));
  prepared[id] = {
    file: `.cache/mockups/${frameFile}`,
    mask: `.cache/mockups/${maskFile}`,
    width: info.width,
    height: info.height,
    screen,
    model: device.model,
    sha256,
    frameSHA256: sha256,
    originalURL: device.originalURL,
    archivePath: device.archivePath,
    license: sources.license,
    source: sources.source,
    provider: sources.provider,
    official: true,
  };
  console.log(`${device.model}: ${info.width} × ${info.height}, display ${screen.width} × ${screen.height}`);
}

const temporaryManifest = resolve(output, `manifest.apple-${process.pid}.json`);
await writeFile(temporaryManifest, `${JSON.stringify(prepared, null, 2)}\n`);
await rename(temporaryManifest, resolve(output, 'manifest.json'));
