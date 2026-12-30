// 32 original illustration recipes. The small paintings are palette/technique studies, not model outputs.
const rows = [
  [
    "晨雾水彩",
    "纸上绘",
    "湿画法铺开浅色，边缘自然晕染，让纸白成为清晨漫射光。",
    "f1ead7 a1bbab 627b83 e6af7d",
    "wash",
  ],
  [
    "蓝晒植物志",
    "纸上绘",
    "以深普鲁士蓝和象牙白做蓝晒印相，植物轮廓像自然留下的光影。",
    "163852 286a90 91bfd0 eadfc0",
    "print",
  ],
  [
    "矿彩山庭",
    "纸上绘",
    "取石青、石绿、赭石，叠加细密矿物颗粒；峰峦轮廓舒缓，平远构图。",
    "dfcca3 729e88 375f65 c28364",
    "grain",
  ],
  [
    "木炭夜行",
    "纸上绘",
    "粗炭线刻出主要轮廓，用擦拭制造灰阶和黑暗中的留白。",
    "e2d7c9 9e9589 383a3c f5e8c7",
    "hatch",
  ],
  [
    "蜡笔野餐",
    "纸上绘",
    "在粗纹纸上用橙黄、莓红和薄荷绿蜡笔，保留短笔触与不规则轮廓。",
    "f4dfa9 8fb296 75635b df795f",
    "grain",
  ],
  [
    "钢笔旅行簿",
    "纸上绘",
    "细钢笔勾线、交叉排线刻画体积，留一小块淡赭色作旅行速写点缀。",
    "f4ebd6 c8b89c 424e53 bc7849",
    "hatch",
  ],
  [
    "岩彩黄昏",
    "纸上绘",
    "平涂哑光岩彩，以褐紫阴影衬托金黄色逆光，表面带砂砾感。",
    "e6bd85 ad826b 67607a f7da82",
    "grain",
  ],
  [
    "墨韵雨巷",
    "纸上绘",
    "淡墨层叠，侧锋干笔勾出雨中边缘，大面积雾白，只留一处朱红。",
    "efede3 a6b5ac 455758 c56b53",
    "wash",
  ],
  [
    "双色孔版",
    "版画铺",
    "用橘红和钴蓝叠色印刷，网点和轻微错版可见，大块留白。",
    "f0e4cc ec7451 365c9c f4b65a",
    "offset",
  ],
  [
    "黑白木刻",
    "版画铺",
    "高反差黑白木刻，短促刀痕追随物体转折，不用平滑渐变。",
    "f2e3c2 454f50 232e31 dbb673",
    "hatch",
  ],
  [
    "石版海报",
    "版画铺",
    "用雾蓝和砖红双色石版画，蜡质笔触、厚实剪影与简洁远景。",
    "eddfc1 83a4af 4b6375 c76b4d",
    "grain",
  ],
  [
    "橡皮章小镇",
    "版画铺",
    "像手刻橡皮章一样简化外形；印泥边缘偶有缺口，保留纸张纤维。",
    "edd6aa 91a48c 446351 ce7766",
    "print",
  ],
  [
    "丝网暮色",
    "版画铺",
    "以紫蓝、番茄红和暖米色大色面做丝网套印，色层边界干净。",
    "f5d6ac 9992bf 554a84 e77562",
    "offset",
  ],
  [
    "报刊点阵",
    "版画铺",
    "用大小网点表示层次，轮廓明确；色数限定为炭黑、旧纸黄及朱红。",
    "e4d2aa b6ad99 49464d de7357",
    "dots",
  ],
  [
    "铜版微光",
    "版画铺",
    "细长弧线密排形成阴影，把高光留为暖铜色纸面，不用纯黑填充。",
    "d9b68e a78e73 665d5a e3c49c",
    "hatch",
  ],
  [
    "剪纸花窗",
    "版画铺",
    "用连续的红纸剪影和镂空负形塑造图像，边角保留轻微折纸痕。",
    "f7dea8 e78868 a7424e f5b667",
    "cut",
  ],
  [
    "赛璐璐午后",
    "动画格",
    "用清晰手绘外轮廓、两级硬边阴影和饱和而克制的背景色表现日光。",
    "cae7df 80b99b 436779 eda463",
    "flat",
  ],
  [
    "粉彩分镜",
    "动画格",
    "像动画前期色彩脚本，先以五六块暖粉灰概括明暗，让形体轻盈。",
    "eed4ce b7a9bb 777d9c e5a47d",
    "wash",
  ],
  [
    "霓虹雨夜",
    "动画格",
    "用深蓝紫的城市剪影衬托青色与珊瑚粉的边光；雨后反射斜向延伸。",
    "272944 665989 34597d f69bae",
    "neon",
  ],
  [
    "像素海岸",
    "动画格",
    "仿低分辨率像素背景，以清楚的阶梯边和限制色板造型，避免平滑滤镜。",
    "e6d5ab 79b5b2 486789 f1af75",
    "pixel",
  ],
  [
    "平面几何片",
    "动画格",
    "把主体拆成圆弧、梯形和三角平面，使用色相对比而非渐变。",
    "e8d9bd 85afb0 39586d e58d59",
    "geo",
  ],
  [
    "墨线漫画",
    "动画格",
    "刻意变化轮廓粗细，用留白和少量点网阴影分出前后景。",
    "ecede2 aab5aa 37444d ccbf9e",
    "dots",
  ],
  [
    "玻璃星岛",
    "动画格",
    "以蓝绿色半透明玻璃块叠出空间，轮廓处添加小面积冷亮反光。",
    "bedee0 76c3bf 467895 f0c58d",
    "glass",
  ],
  [
    "深海荧光",
    "动画格",
    "用靛青暗场和有限荧光色描边，把星点与微光集中在主体周围。",
    "182e47 327f88 22576b 97e2bc",
    "neon",
  ],
  [
    "软陶定格",
    "手作间",
    "用柔软彩泥塑形，边界圆润，表面有轻微指纹，柔光棚拍般的短阴影。",
    "ead8b5 91aa8c 6e798c d98d74",
    "clay",
  ],
  [
    "毛毡剧场",
    "手作间",
    "以层叠羊毛毡制作微缩布景，轮廓绒软，针脚细而可见。",
    "e8ceba a5a4ad 717587 d59087",
    "felt",
  ],
  [
    "纸雕舞台",
    "手作间",
    "用几层不同明度的硬纸切出远近，单侧照明强调层与层之间短投影。",
    "f1dcb1 b8b791 647c85 e2926b",
    "cut",
  ],
  [
    "彩窗拼片",
    "手作间",
    "用不规则有色玻璃拼出主体，深灰铅条勾边，光线从背后透过。",
    "f0ddb3 77b4a8 527c91 ca895f",
    "glass",
  ],
  [
    "刺绣明信片",
    "手作间",
    "用短长针和链式绣表现轮廓，亚麻布底透出，丝线方向随形体改变。",
    "e9d7b4 8ba896 5c6d77 d98f73",
    "felt",
  ],
  [
    "低多边形岛",
    "手作间",
    "以低多边形三角面塑造造型，每个面仅用一种明度，保留折面边线。",
    "e5cfae 90aaa0 58788a e3a573",
    "geo",
  ],
  [
    "蜡染蓝布",
    "手作间",
    "深浅靛蓝和米白布纹，蜡线形成细裂纹与不完全对称的负形。",
    "d3ddce 728e9a 385d74 e9dbb6",
    "print",
  ],
  [
    "铅皮玩具",
    "手作间",
    "借鉴彩绘铁皮玩具的亮漆、压边和圆铆钉，用柔和高光表达弧面。",
    "e4d7b0 85a4af 576479 d58b67",
    "clay",
  ],
];
export const looks = rows.map(([name, group, recipe, palette, tech], i) => ({
  id: i + 1,
  name,
  group,
  recipe,
  colors: palette.split(" ").map((c) => "#" + c),
  tech,
}));
export function painting(canvas, l) {
  const w = 256,
    h = 152;
  canvas.width = w;
  canvas.height = h;
  const c = canvas.getContext("2d"),
    [sky, far, ink, hot] = l.colors;
  let seed = l.id * 737;
  const rand = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const fill = (color, points) => {
    c.fillStyle = color;
    c.beginPath();
    points.forEach(([x, y], i) => (i ? c.lineTo(x, y) : c.moveTo(x, y)));
    c.closePath();
    c.fill();
  };
  const disc = (x, y, r, color) => {
    c.fillStyle = color;
    c.beginPath();
    c.arc(x, y, r, 0, 7);
    c.fill();
  };
  const line = (x, y, X, Y, color, width = 1) => {
    c.strokeStyle = color;
    c.lineWidth = width;
    c.beginPath();
    c.moveTo(x, y);
    c.lineTo(X, Y);
    c.stroke();
  };
  c.fillStyle = sky;
  c.fillRect(0, 0, w, h);
  disc(174, 44, 22, hot);
  fill(far, [
    [0, 92],
    [48, 65],
    [66, 73],
    [96, 54],
    [127, 73],
    [148, 64],
    [202, 88],
    [256, 68],
    [256, 152],
    [0, 152],
  ]);
  fill(ink, [
    [0, 110],
    [35, 100],
    [66, 104],
    [101, 89],
    [131, 92],
    [155, 83],
    [197, 97],
    [222, 93],
    [256, 106],
    [256, 152],
    [0, 152],
  ]);
  fill(far, [
    [105, 109],
    [151, 105],
    [172, 152],
    [132, 152],
    [139, 135],
  ]);
  c.fillStyle = sky;
  c.fillRect(73, 77, 32, 27);
  fill(hot, [
    [67, 80],
    [89, 59],
    [111, 79],
  ]);
  c.fillStyle = ink;
  c.fillRect(87, 89, 7, 15);
  c.fillRect(77, 85, 5, 5);
  c.fillRect(97, 85, 5, 5);
  for (const x of [31, 42, 210, 222]) {
    let y = 90 + rand() * 14;
    line(x, y, x, y - 28, ink, 2);
    fill(ink, [
      [x - 7, y - 6],
      [x, y - 30],
      [x + 7, y - 6],
    ]);
  }
  if (l.tech === "pixel") {
    let mini = document.createElement("canvas");
    mini.width = 48;
    mini.height = 28;
    mini.getContext("2d").drawImage(canvas, 0, 0, 48, 28);
    c.imageSmoothingEnabled = false;
    c.drawImage(mini, 0, 0, w, h);
  }
  if (l.tech === "geo" || l.tech === "glass") {
    c.globalAlpha = 0.24;
    for (let i = 0; i < 24; i++) {
      let x = rand() * w,
        y = rand() * h;
      fill(i % 2 ? hot : sky, [
        [x, y],
        [x + 25, y - 15],
        [x + 38, y + 21],
      ]);
    }
  }
  if (l.tech === "cut" || l.tech === "offset") {
    c.globalAlpha = 0.6;
    line(68, 81, 88, 60, hot, 4);
    line(111, 79, 91, 60, sky, 3);
    line(145, 107, 157, 135, hot, 3);
  }
  if (l.tech === "clay") {
    let g = c.createRadialGradient(89, 61, 1, 105, 94, 65);
    g.addColorStop(0, "#fff9");
    g.addColorStop(1, "#0000");
    c.fillStyle = g;
    c.fillRect(55, 44, 82, 72);
  }
  if (l.tech === "dots") {
    c.globalAlpha = 0.3;
    for (let x = 1; x < w; x += 5) for (let y = x % 2; y < h; y += 5) disc(x, y, y > 90 ? 1.15 : 0.6, ink);
  }
  if (l.tech === "hatch" || l.tech === "felt" || l.tech === "print") {
    c.globalAlpha = 0.27;
    for (let i = 0; i < 900; i++) {
      let x = rand() * w,
        y = rand() * h;
      line(x, y, x + (l.tech === "hatch" ? 6 : 2), y - 2, rand() > 0.5 ? ink : sky, 0.85);
    }
  }
  if (l.tech === "wash" || l.tech === "grain") {
    c.globalAlpha = l.tech === "wash" ? 0.045 : 0.14;
    for (let i = 0; i < 1700; i++)
      disc(rand() * w, rand() * h, l.tech === "wash" ? rand() * 7 : rand() * 1.8, i % 2 ? sky : ink);
  }
  if (l.tech === "neon") {
    c.globalAlpha = 0.8;
    for (let i = 0; i < 45; i++) disc(rand() * w, rand() * 78, rand() * 1.3, hot);
    line(71, 78, 89, 61, hot, 2);
  }
  c.globalAlpha = 1;
}
