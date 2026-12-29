import type { ImageMetadata } from 'astro';
import type { SpriteLibrary } from './sprites';

type ImageModule = { default: ImageMetadata };

// Read straight from the app's asset catalog, so new or redrawn sprites reach the site with the next deploy.
const spriteFiles = import.meta.glob<ImageModule>(
  '../../../notchi/notchi/Assets.xcassets/{claude,codex,devin}_*.imageset/sprite_sheet.png',
  { eager: true },
);
const terrainFiles = import.meta.glob<ImageModule>(
  '../../../notchi/notchi/Assets.xcassets/Island{Water*,Ground,Crater}.imageset/background.png',
  { eager: true },
);

const assetName = (path: string) => path.match(/([^/]+)\.imageset/)?.[1] ?? path;

/** Every sheet is one row of square frames. */
export const SPRITES: SpriteLibrary = Object.fromEntries(
  Object.entries(spriteFiles).map(([path, { default: image }]) =>
    [assetName(path), { src: image.src, frames: Math.round(image.width / image.height) }]),
);

const tiles = Object.fromEntries(
  Object.entries(terrainFiles).map(([path, { default: image }]) => [assetName(path), image.src]),
);

export const GROUND_TILE = tiles.IslandGround;
export const CRATER = tiles.IslandCrater;
export const WATER_FRAMES = Array.from({ length: 8 }, (_, frame) => tiles[`IslandWater${frame}`]);
