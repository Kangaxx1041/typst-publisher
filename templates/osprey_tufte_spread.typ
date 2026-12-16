// ============================================================================
// Osprey 拆书库 · 塔夫特镜像对开定型模板 (v3.0-tufte-spread-r2 · Tablet Landscape)
// 协议：一数一落点（Single Source of Truth）· 01–04 主文/轻量边注零复述 + 指针跳转
// 架构：01 博弈底牌 → 02 动态推演 → 03 脆性边界 → 04 跨时代合参 → 05 视觉图版索引 → 06 硬数据快览 → 英文全版 → 双语军语速查
// 版式：无封面镜像对开（奇左偶右 · 中缝 9mm · 主文 110mm / 外栏 75mm · 无页眉 · 通高分界线）
// r2 工程加固：
//   - 补全 4 款静态白名单字体互保回退链，确保 CI `--ignore-system-fonts` 环境下零缺字/零告警；
//   - 修复英文版 `#outcome` 全角冒号混入问题（按 `text.lang` 自动切换 `: ` 与 `：`）；
//   - 统一组件参数同时兼容 string 与 content，杜绝特殊字符转义冲突。
// 引擎：纯原生 Typst 0.12 / 0.13+（零外部依赖 · 2-Pass 必收敛 · 0 Error · 0 Warning）
// ============================================================================

// --- 0. 字体与核心开关配置（对接 CI --input font_* 四款静态白名单注入，互保回退零告警）---
#let _f-cn      = sys.inputs.at("font_cn", default: "Noto Serif CJK SC")
#let _f-en      = sys.inputs.at("font_en", default: "Newsreader")
#let _f-sans    = sys.inputs.at("font_sans", default: "Noto Sans CJK SC")
#let _f-sans-en = sys.inputs.at("font_sans_en", default: "Inter")

#let font-zh = (_f-cn, _f-sans, _f-en, _f-sans-en)
#let font-en = (_f-en, _f-sans-en, _f-cn, _f-sans)

// 无封面开关：true = 第 1 页在左、第 2 页在右（平板双页直开）；false = 第 1 页单独封面在右
#let no-cover = true

// --- 1. 学术专著与红蓝海图配色体系 ---
#let c-ink      = rgb("#1C1B1A")  // 墨黑（主文/标题）
#let c-brick    = rgb("#842B22")  // 暗砖红（红方主色 / 眉标 / 章号 / 边注标题 / 胜负手 / 词条）
#let c-red-bg   = rgb("#F7ECEA")  // 极浅砖红底（红方阵营同色系底色）
#let c-red-bd   = rgb("#E3C8C4")  // 浅砖红微框线
#let c-navy     = rgb("#214263")  // 普鲁士深海军蓝（蓝方主色，与暗砖红同明度低饱和协调）
#let c-blue-bg  = rgb("#ECF1F6")  // 极浅海岩蓝底（蓝方阵营同色系底色）
#let c-blue-bd  = rgb("#C4D2E0")  // 浅海蓝微框线
#let c-stone    = rgb("#5E5850")  // 暖岩灰（页脚页码 / 元数据 / 边注正文 / 页码引用）
#let c-hairline = rgb("#DDD6CB")  // 极细暖灰线（0.5pt 通高分界线与分隔线）
#let c-ivory    = rgb("#FAF8F5")  // 极浅象牙底纹（核心认知锚点与词表分类横条）

// --- 2. 平板双页镜像几何参数（A4: 210mm × 297mm）---
#let page-top     = 15.5mm
#let page-bottom  = 16mm
#let gutter-inner = 9mm           // 收紧中缝：双页拼合 18mm，释放宽度给外栏
#let edge-outer   = 10mm          // 外侧呼吸留白
#let margin-col-w = 75mm          // 辅文栏宽 75mm
#let col-gap      = 6mm           // 主文与辅文栏间距（分界线居中，两侧各留 3mm 呼吸）
#let page-outside = edge-outer + margin-col-w + col-gap // 91mm
#let main-col-w   = 210mm - page-outside - gutter-inner // 110mm（中文 ~30 字黄金行长）
#let full-w       = main-col-w + col-gap + margin-col-w // 191mm

// 判断当前页在平板双页中是否为左页（左页外栏在左，右页外栏在右）
#let is-left-pg(p) = if no-cover { calc.odd(p) } else { calc.even(p) }

// 通栏容器（向当前页外侧扩展至完整 191mm）
#let full-width(body) = context {
  let left-pg = is-left-pg(here().page())
  if left-pg {
    pad(left: -(margin-col-w + col-gap), body)
  } else {
    pad(right: -(margin-col-w + col-gap), body)
  }
}

// --- 3. 全局文档与页面包装（无页眉 + 通高连续分界线 + 极简纯灰左下/右下页码）---
#let osprey-tufte-doc(body) = {
  set page(
    paper: "a4",
    binding: if no-cover { right } else { left },
    margin: (
      inside: gutter-inner,
      outside: page-outside,
      top: page-top,
      bottom: page-bottom,
    ),
    header: none,
    footer-descent: 5.5mm,
    // 正文栏与辅文栏分界线一通到底（位于页面背景层，题头白底与词表分类横条自然遮断）
    background: context {
      let left-pg = is-left-pg(here().page())
      let div-x = if left-pg {
        edge-outer + margin-col-w + col-gap / 2
      } else {
        gutter-inner + main-col-w + col-gap / 2
      }
      place(
        top + left,
        dx: div-x,
        dy: page-top,
        line(
          start: (0pt, 0pt),
          end: (0pt, 297mm - page-top - page-bottom),
          stroke: 0.5pt + c-hairline,
        ),
      )
    },
    // 极简纯灰页脚：仅保留左页左下角 / 右页右下角「页码 / 总页数」
    footer: context {
      let p = here().page()
      let total = counter(page).final().first()
      let left-pg = is-left-pg(p)
      let p-str = if p < 10 { "0" + str(p) } else { str(p) }
      let t-str = if total < 10 { "0" + str(total) } else { str(total) }
      let page-num = text(font: font-en, size: 8pt, fill: c-stone, p-str + " / " + t-str)
      let ftr = block(
        width: 100%,
        if left-pg {
          align(left, page-num)
        } else {
          align(right, page-num)
        },
      )
      if left-pg { pad(left: -(margin-col-w + col-gap), ftr) } else { pad(right: -(margin-col-w + col-gap), ftr) }
    },
  )

  set text(
    font: font-zh,
    size: 10pt,
    fill: c-ink,
    lang: "zh",
    region: "cn",
  )
  set par(
    leading: 1.04em,
    spacing: 1.32em,
    justify: true,
  )
  body
}

#let zh-edition(body) = {
  set text(font: font-zh, size: 10pt, fill: c-ink, lang: "zh", region: "cn")
  set par(leading: 1.04em, spacing: 1.32em, justify: true)
  body
}

#let en-edition(body) = {
  pagebreak(weak: true)
  set text(font: font-en, size: 10pt, fill: c-ink, lang: "en", region: "gb")
  set par(leading: 0.78em, spacing: 1.08em, justify: true)
  body
}

#let glossary-edition(body) = {
  pagebreak(weak: true)
  set text(font: font-zh, size: 9.5pt, fill: c-ink, lang: "zh", region: "cn")
  set par(leading: 0.96em, spacing: 1.15em, justify: true)
  body
}

// 辅助函数：垂直辅文条目栈（条间距严格大于折行行间距）
#let render-items(items, item-gap: 0.88em) = {
  if type(items) == array {
    stack(dir: ttb, spacing: item-gap, ..items)
  } else {
    items
  }
}

// --- 4. 纯净确定性塔夫特镜像引擎（#tufte-row，2-Pass 必收敛，零 query 震荡）---
#let tufte-row(
  margin-title: none,
  margin-body,
  main-body,
  tail: none,
  main-fill: none,
  main-accent: false,
  bottom-rule: false,
  gap-above: 3.8mm,
  gap-below: 4.8mm,
  margin-size: 7.8pt,
  margin-title-size: 8.1pt,
  margin-match-main-leading: false,
) = context {
  let is-en = text.lang == "en"

  // 辅文内部间距严格分级：折行行距 (1.54mm) < 辅文段间距 (2.15mm) <= 标题→正文间距 (2.50mm) << 跨块间距 (≥4.8mm)
  let m-leading = if margin-match-main-leading {
    if is-en { 0.78em } else { 1.04em }
  } else {
    if is-en { 0.48em } else { 0.56em }
  }
  let m-item-gap = if margin-match-main-leading {
    if is-en { 0.96em } else { 1.18em }
  } else {
    if is-en { 0.68em } else { 0.78em }
  }
  let m-title-gap = if margin-title-size >= 9.5pt {
    2.8mm
  } else if is-en {
    2.2mm
  } else {
    2.5mm
  }

  // 顶距基线精准对齐：核心认知锚点象牙框(top: 2.8mm, 10pt) 与外栏(8.1pt) 基线齐平
  let m-top-inset = if main-accent {
    3.4mm
  } else if margin-title-size >= 9.5pt {
    if bottom-rule { 0.8mm } else { 0.3mm }
  } else {
    if bottom-rule { 1.2mm } else { 0.85mm }
  }

  let has-m-title = margin-title != none and margin-title != "" and margin-title != []
  let has-m-body = margin-body != none and margin-body != "" and margin-body != [] and not (type(margin-body) == array and margin-body.len() == 0)

  let m-box = block(
    width: margin-col-w,
    inset: (top: m-top-inset, bottom: 0.4mm),
    stroke: none,
    {
      set align(left)
      set par(leading: m-leading, spacing: m-item-gap, justify: false)
      set text(size: margin-size, fill: c-stone)
      if has-m-title {
        block(
          above: 0pt,
          below: if has-m-body { m-title-gap } else { 0pt },
          text(weight: "bold", fill: c-brick, size: margin-title-size, margin-title),
        )
      }
      if has-m-body {
        block(
          above: 0pt,
          below: 0pt,
          render-items(margin-body, item-gap: m-item-gap),
        )
      }
    },
  )

  let b-content = if tail != none {
    {
      main-body
      v(3.4mm)
      tail
    }
  } else {
    main-body
  }

  let b-box = block(
    width: main-col-w,
    fill: main-fill,
    inset: if main-accent {
      (left: 3.2mm, right: 3.2mm, top: 2.8mm, bottom: 2.8mm)
    } else if bottom-rule {
      (top: 0.8mm, bottom: 2.4mm)
    } else {
      (y: 0.3mm)
    },
    stroke: if main-accent {
      (top: 0.55pt + c-hairline, bottom: 0.55pt + c-hairline)
    } else {
      none
    },
    b-content,
  )

  let row-h = calc.max(measure(m-box).height, measure(b-box).height)
  let final-gap = if tail != none { 5.0mm } else { gap-below }

  block(
    breakable: false,
    above: gap-above,
    width: main-col-w,
    height: row-h + if bottom-rule { 1.5mm } else { 0mm },
    below: final-gap,
    stroke: if bottom-rule { (bottom: 0.4pt + c-hairline) } else { none },
    {
      context {
        let left-pg = is-left-pg(here().page())
        let x-offset = if left-pg {
          -(margin-col-w + col-gap)
        } else {
          main-col-w + col-gap
        }
        place(top + left, dx: x-offset, dy: 0pt, m-box)
      }
      b-box
    },
  )
}

// --- 5. 语义组件别名 ---

// 0) 核心认知锚点 + 外栏核心量化基准
#let core-anchor(margin-title, margin-items, anchor-title, anchor-body) = tufte-row(
  margin-title: margin-title,
  margin-items,
  [
    #text(weight: "bold", fill: c-brick, size: 10pt)[#anchor-title]\
    #anchor-body
  ],
  main-fill: c-ivory,
  main-accent: true,
  bottom-rule: false,
  gap-above: 0pt,
  gap-below: 2mm,
)

// 1) 正文配轻量边注（支持可选 tail 参数无缝承接紧随其后的胜负手）
#let paired-para(margin-title, margin-body, main-body, tail: none) = tufte-row(
  margin-title: margin-title,
  margin-body,
  main-body,
  tail: tail,
  bottom-rule: false,
  gap-above: 3.8mm,
  gap-below: 4.8mm,
)

// 2) 05 视觉与图版索引条目（辅文栏字号放大至 10pt，与正文栏一致）
#let plate-row(margin-title, margin-body, main-body, bottom-rule: true) = tufte-row(
  margin-title: margin-title,
  margin-body,
  main-body,
  bottom-rule: bottom-rule,
  gap-above: 3.2mm,
  gap-below: 3.4mm,
  margin-size: 10pt,
  margin-title-size: 10pt,
  margin-match-main-leading: true,
)

// 3) 06 关键装备与硬数据快览条目（模块名 10pt 居外栏，完整规格明细居正文栏）
#let spec-row(margin-title, margin-sub, main-items, bottom-rule: true) = context {
  let is-en = text.lang == "en"
  let spec-leading = if is-en { 0.72em } else { 0.94em }
  let spec-gap     = if is-en { 0.96em } else { 1.18em }
  tufte-row(
    margin-title: margin-title,
    margin-sub,
    {
      set text(size: 9.4pt, fill: c-ink)
      set par(leading: spec-leading, spacing: spec-gap, justify: true)
      render-items(main-items, item-gap: spec-gap)
    },
    bottom-rule: bottom-rule,
    gap-above: 3.4mm,
    gap-below: 3.8mm,
    margin-size: 8.4pt,
    margin-title-size: 10pt,
    margin-match-main-leading: false,
  )
}

// 4) 双语军语速查条目（词条与页码居外栏，精确释义居正文栏）
#let index-row(margin-title, margin-body, main-body, bottom-rule: true) = tufte-row(
  margin-title: margin-title,
  margin-body,
  main-body,
  bottom-rule: bottom-rule,
  gap-above: 2.8mm,
  gap-below: 3.0mm,
)

// --- 6. 红蓝阵营色彩组件（暗砖红+浅砖粉底 / 普鲁士深海军蓝+浅海岩蓝底）---
#let faction-heading(side, title) = {
  let is-red = side == "red"
  let fg = if is-red { c-brick } else { c-navy }
  let bg = if is-red { c-red-bg } else { c-blue-bg }
  let bd = if is-red { c-red-bd } else { c-blue-bd }
  v(6.5mm, weak: true)
  block(
    breakable: false,
    sticky: true,
    above: 0pt,
    width: 100%,
    fill: bg,
    stroke: (top: 0.45pt + bd, bottom: 0.45pt + bd),
    inset: (left: 2.8mm, right: 2.8mm, top: 1.7mm, bottom: 1.7mm),
    below: 3mm,
    {
      set par(leading: 0.80em, justify: false)
      text(size: 10pt, weight: "bold", fill: fg, title)
    },
  )
}

#let red-tag(label) = {
  box(
    fill: c-red-bg,
    stroke: 0.45pt + c-red-bd,
    inset: (x: 4pt, y: 0pt),
    outset: (y: 1.9pt),
    radius: 1.5pt,
    text(size: 8.8pt, weight: "bold", fill: c-brick, label),
  )
  h(4.5pt)
}

#let blue-tag(label) = {
  box(
    fill: c-blue-bg,
    stroke: 0.45pt + c-blue-bd,
    inset: (x: 4pt, y: 0pt),
    outset: (y: 1.9pt),
    radius: 1.5pt,
    text(size: 8.8pt, weight: "bold", fill: c-navy, label),
  )
  h(4.5pt)
}

// --- 7. 各级标题与结构组件（题头白底遮断背景分界线；严格“上远下近”间距）---
#let masthead(kicker, title, subtitle, en-sub, meta1, meta2) = full-width({
  block(
    width: 100%,
    fill: white,
    outset: (top: 0.6mm),
    inset: (top: 2.8mm, bottom: 3.5mm),
    stroke: (top: 1.8pt + c-brick, bottom: 0.55pt + c-hairline),
    {
      set par(justify: false, spacing: 0.48em, leading: 0.80em)
      text(size: 8pt, weight: "bold", fill: c-brick, tracking: 0.06em, kicker)
      v(1.5mm)
      text(size: 19pt, weight: "bold", fill: c-ink, title)
      if subtitle != none and subtitle != "" {
        v(1.2mm)
        text(size: 11pt, fill: rgb("#4A453F"), subtitle)
      }
      if en-sub != none and en-sub != "" {
        v(1mm)
        text(font: font-en, size: 9.8pt, style: "italic", fill: c-brick, en-sub)
      }
      v(2.5mm)
      line(length: 100%, stroke: 0.4pt + c-hairline)
      v(2mm)
      text(size: 8.2pt, fill: c-stone)[#meta1]
      v(0.8mm)
      text(size: 8.2pt, fill: c-stone)[#meta2]
    },
  )
  v(3.5mm)
})

#let sec-heading(num, title) = {
  v(11mm, weak: true)
  block(
    breakable: false,
    sticky: true,
    above: 0pt,
    width: 100%,
    inset: (bottom: 2.2mm),
    below: 4.2mm,
    stroke: (bottom: 0.6pt + c-hairline),
    {
      set par(leading: 0.80em, justify: false)
      text(size: 12.5pt, weight: "bold", fill: c-brick)[#num]
      h(2mm)
      text(size: 12.5pt, weight: "bold", fill: c-ink)[#title]
    },
  )
}

#let sub-heading(title, accent: false) = {
  v(6.8mm, weak: true)
  block(
    breakable: false,
    sticky: true,
    above: 0pt,
    below: 2.8mm,
    {
      set par(leading: 0.82em, justify: false)
      text(
        size: 10.3pt,
        weight: "bold",
        fill: if accent { c-brick } else { c-ink },
        title,
      )
    },
  )
}

// 阶段胜负手收束条：按中英文自动切换标点（中文 `：`，英文 `: `）
#let outcome(label-str, body, above: 3.4mm, below: 5mm) = context {
  let is-en = text.lang == "en"
  let colon = if is-en { ": " } else { "：" }
  block(
    breakable: false,
    above: above,
    inset: (top: 0.5mm, bottom: 0.5mm),
    stroke: none,
    below: below,
    {
      set par(leading: if is-en { 0.72em } else { 0.96em })
      text(size: 9.2pt, style: "italic", fill: c-brick)[#text(weight: "bold")[▸ #label-str#colon]#body]
    },
  )
}

#let glossary-cat(title) = {
  v(6.5mm, weak: true)
  block(
    breakable: false,
    sticky: true,
    width: main-col-w,
    below: 3mm,
    context {
      let left-pg = is-left-pg(here().page())
      let cat-box = block(
        width: full-w,
        fill: c-ivory,
        inset: (left: 3.5mm, right: 3.5mm, top: 2.1mm, bottom: 2.1mm),
        stroke: (top: 0.5pt + c-hairline, bottom: 0.5pt + c-hairline),
        text(size: 9pt, weight: "bold", fill: c-brick, title),
      )
      if left-pg {
        pad(left: -(margin-col-w + col-gap), cat-box)
      } else {
        pad(right: -(margin-col-w + col-gap), cat-box)
      }
    },
  )
}
