/** Only the private, validated data catalog. Never import upstream atlas.js. */
export async function loadCatalog() {
  const response = await fetch("./api/catalog", {
    credentials: "same-origin",
    cache: "no-store",
    headers: { "x-neo-style": "art-v1" },
  });
  if (!response.ok) throw Error("FrameAtlas 私有图鉴未安装或不可读；请先恢复图鉴。");
  const c = await response.json();
  if (
    c.revision !== "fbaf6a9cb6c64d39ffa0eb869817445d5b25f379" ||
    c.source !== "https://github.com/lhlGitHub/frame-atlas" ||
    c.styles?.length !== 32
  )
    throw Error("FrameAtlas 数据版本不一致。");
  for (const [n, l] of c.styles.entries()) {
    if (
      l.id !== n + 1 ||
      !l.name ||
      !l.group ||
      !l.recipe ||
      l.images?.length !== l.scenes?.length ||
      ![1, 2].includes(l.images?.length) ||
      !l.images.every((i, j) => i.name === `${n + 1}-${j + 1}.webp`)
    ) {
      throw Error("FrameAtlas 样片映射不一致。");
    }
  }
  return c.styles;
}
