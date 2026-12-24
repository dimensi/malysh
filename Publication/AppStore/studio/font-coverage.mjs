// Read the Unicode cmap for the bundled TrueType font, not browser fallback.
export function missingGlyphs(font, alphabet) {
  const view = new DataView(font.buffer, font.byteOffset, font.byteLength);
  const u16 = (offset) => view.getUint16(offset);
  const u32 = (offset) => view.getUint32(offset);
  let cmap;
  for (let i = 0; i < u16(4); i++) {
    const at = 12 + i * 16;
    if (u32(at) === 0x636d6170) cmap = u32(at + 8); // cmap
  }
  if (cmap == null) throw new Error("В шрифте нет таблицы cmap.");
  const supports = (cp) => {
    for (let i = 0; i < u16(cmap + 2); i++) {
      const record = cmap + 4 + i * 8;
      const platform = u16(record), encoding = u16(record + 2);
      if (platform !== 0 && !(platform === 3 && [1, 10].includes(encoding))) continue;
      const start = cmap + u32(record + 4);
      const format = u16(start);
      if (format === 12) {
        for (let j = 0; j < u32(start + 12); j++) {
          const group = start + 16 + j * 12;
          const first = u32(group);
          if (cp >= first && cp <= u32(group + 4) && u32(group + 8) + cp - first !== 0)
            return true;
        }
      }
      if (format !== 4 || cp > 0xffff) continue;
      const count = u16(start + 6) / 2;
      const endCodes = start + 14;
      const startCodes = endCodes + count * 2 + 2;
      const deltas = startCodes + count * 2;
      const ranges = deltas + count * 2;
      for (let j = 0; j < count; j++) {
        if (cp < u16(startCodes + j * 2) || cp > u16(endCodes + j * 2)) continue;
        const at = ranges + j * 2;
        const range = u16(at), delta = u16(deltas + j * 2);
        const glyph = range ? u16(at + range + (cp - u16(startCodes + j * 2)) * 2) : cp;
        if (glyph && ((glyph + delta) & 0xffff)) return true;
      }
    }
    return false;
  };
  return [...new Set(alphabet)].filter((letter) => !supports(letter.codePointAt(0)));
}
