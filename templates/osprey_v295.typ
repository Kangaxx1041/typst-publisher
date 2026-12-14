// =========================================================================
// Osprey 拆书库 · Typst 基准模板 (v2.9.5-Parity r4 · 行内徽章精准居中版)
// - 基于 r3 基线：英文行距锁定 r2；中文行距 1.58em 对齐 v2.9.5；H1 下划线 7.5pt 净空；矢量圆点 bullet
// - _inline-badge 启用 palt 裁齐中文全角方括号外侧空白，锁定 bounds 墨迹边界并设 baseline: 16%
// =========================================================================

#let _f-cn = sys.inputs.at("font_cn", default: "Noto Serif CJK SC")
#let _f-en = sys.inputs.at("font_en", default: "Newsreader")
#let _f-sans = sys.inputs.at("font_sans", default: "Noto Sans CJK SC")
#let _f-sans-en = sys.inputs.at("font_sans_en", default: "Inter")

#let THEME = (
  // 字体回退链（4 款白名单静态字体内静默回退）
  font-cn: (_f-cn, _f-sans, _f-en, _f-sans-en),
  font-en: (_f-en, _f-sans-en, _f-cn, _f-sans),
  font-sans: (_f-sans, _f-sans-en, _f-cn),
  font-sans-en: (_f-sans-en, _f-sans, _f-en, _f-cn),

  // 纸张与边距（未来平板微调主入口）
  page-fill: white,
  margin-top: 38pt,
  margin-bottom: 44pt,
  margin-left: 44pt,
  margin-right: 44pt,

  // 基准行距与段距（英文保持 r2 不动；中文对标 v2.9.5 Google Docs 实测呼吸感）
  zh-leading: 1.58em,       // 10pt 中文基线距 ≈ 23.1pt（对标 v2.9.5）
  zh-par-gap: 19.5pt,       // 中文列表/段间（比行内多 3.7pt 呼吸）
  en-leading: 1.12em,       // 10pt 英文基线距 ≈ 18.0pt（保持 r2）
  en-par-gap: 16.5pt,       // 英文列表/段间（保持 r2）
  en-cross-gap: 18.5pt,     // 英文 04 节跨时代列表项间距（保持 r2）

  // 色板
  navy: rgb("#1B365D"),
  navy-soft: rgb("#2C4A75"),
  red: rgb("#9E2A2B"),
  red-bg: rgb("#FCF3F3"),
  blue: rgb("#2B5B84"),
  blue-bg: rgb("#F1F6FA"),
  slate-tag: rgb("#4B5563"),
  slate-tag-bg: rgb("#F3F4F6"),
  ink: rgb("#1F2429"),
  ink-sub: rgb("#374151"),
  muted: rgb("#6B7280"),
  divider: rgb("#94A3B8"),

  header-bg: rgb("#F4F6F8"),
  header-border: rgb("#94A3B8"),
  bluf-bg: rgb("#EEF3F8"),
  bluf-ink: rgb("#152238"),
  outcome-bg: rgb("#F8FAFC"),
  outcome-ink: rgb("#1E293B"),
  tech-bg: rgb("#F7F6F1"),
  tech-border: rgb("#8B8578"),
  tech-title-ink: rgb("#5C574E"),
  tech-ink: rgb("#2D2A26"),
  glossary-border: rgb("#E2E8F0"),

  // 容器统一左轴几何
  box-indent: 10pt,
  box-indent-end: 4pt,
  box-border-w: 3pt,
  box-pad-l: 8pt,
  box-pad-r: 8pt,
)

#let _bullet-dot(radius, top-pad, col) = pad(top: top-pad)[#circle(radius: radius, fill: col)]

#let osprey-doc(body) = {
  set page(
    paper: "a4",
    margin: (
      top: THEME.margin-top,
      bottom: THEME.margin-bottom,
      left: THEME.margin-left,
      right: THEME.margin-right,
    ),
    fill: THEME.page-fill,
    header: none,
    footer-descent: 18pt,
    footer: context {
      align(center)[
        #set text(font: THEME.font-sans-en, size: 8pt, fill: THEME.muted, weight: "regular")
        #counter(page).display("1 / 1", both: true)
      ]
    },
  )
  set text(font: THEME.font-cn, size: 10pt, fill: THEME.ink, lang: "zh", region: "cn")
  set par(justify: false, leading: THEME.zh-leading, spacing: THEME.zh-par-gap)
  body
}

#let zh-edition(body) = {
  set text(font: THEME.font-cn, size: 10pt, fill: THEME.ink, lang: "zh", region: "cn")
  set par(justify: false, leading: THEME.zh-leading, spacing: THEME.zh-par-gap)
  body
}

#let en-edition(body) = {
  pagebreak(weak: true)
  set text(font: THEME.font-en, size: 10pt, fill: THEME.ink, lang: "en", region: "us")
  set par(justify: false, leading: THEME.en-leading, spacing: THEME.en-par-gap)
  body
}

// ---------- 1. 标题与正文基础块 ----------

#let doc-title(lang: "zh", body) = {
  let is-en = lang == "en"
  block(
    sticky: true,
    above: 0pt,
    below: 14pt,
  )[
    #set text(
      font: if is-en { THEME.font-en } else { THEME.font-cn },
      size: if is-en { 14.6pt } else { 15.8pt },
      weight: "bold",
      fill: THEME.navy,
    )
    #set par(leading: if is-en { 0.90em } else { 1.05em })
    #body
  ]
}

#let sec-h1(lang: "zh", cross-era: false, body) = {
  let is-en = lang == "en"
  block(
    width: 100%,
    sticky: true,
    above: if is-en { 26pt } else { 28pt },
    below: if is-en { if cross-era { 16pt } else { 15pt } } else { 17pt },
    inset: (bottom: 7.5pt),
    stroke: (bottom: 1.5pt + THEME.navy),
  )[
    #set text(
      font: if is-en { THEME.font-en } else { THEME.font-cn },
      size: if is-en { 12.2pt } else { 12pt },
      weight: "bold",
      fill: THEME.navy,
    )
    #set par(leading: if is-en { 0.95em } else { 1.15em })
    #body
  ]
}

#let sec-h2(lang: "zh", after-h1: false, body) = {
  let is-en = lang == "en"
  block(
    sticky: true,
    above: if after-h1 {
      if is-en { 15pt } else { 17pt }
    } else {
      if is-en { 22pt } else { 24pt }
    },
    below: if is-en { 14pt } else { 16pt },
  )[
    #set text(
      font: if is-en { THEME.font-en } else { THEME.font-cn },
      size: if is-en { 10.6pt } else { 10.5pt },
      weight: "bold",
      fill: THEME.ink,
    )
    #set par(leading: if is-en { 1.00em } else { 1.25em })
    #body
  ]
}

#let body-par(lang: "zh", body) = {
  let is-en = lang == "en"
  block(
    breakable: true,
    above: 0pt,
    below: if is-en { THEME.en-par-gap } else { THEME.zh-par-gap },
  )[
    #set text(
      font: if is-en { THEME.font-en } else { THEME.font-cn },
      size: 10pt,
      fill: THEME.ink,
    )
    #set par(leading: if is-en { THEME.en-leading } else { THEME.zh-leading })
    #body
  ]
}

#let osprey-bullet(lang: "zh", cross-era: false, body) = {
  let is-en = lang == "en"
  block(
    breakable: true,
    above: 0pt,
    below: if is-en {
      if cross-era { THEME.en-cross-gap } else { THEME.en-par-gap }
    } else {
      THEME.zh-par-gap
    },
  )[
    #set text(
      font: if is-en { THEME.font-en } else { THEME.font-cn },
      size: 10pt,
      fill: THEME.ink,
    )
    #set par(leading: if is-en { THEME.en-leading } else { THEME.zh-leading })
    #pad(left: 10pt)[
      #grid(
        columns: (10pt, 1fr),
        column-gutter: 0pt,
        _bullet-dot(
          if is-en { 1.50pt } else { 1.55pt },
          if is-en { 2.7pt } else { 2.1pt },
          THEME.ink,
        ),
        body,
      )
    ]
  ]
}

// ---------- 2. 结构化容器（事实头栏 / BLUF / 双暖灰盒 / 胜负手） ----------

#let fact-box(lang: "zh", ..lines) = {
  let is-en = lang == "en"
  pad(left: THEME.box-indent, right: THEME.box-indent-end)[
    #block(
      width: 100%,
      breakable: false,
      above: 0pt,
      below: if is-en { 9pt } else { 8pt },
      fill: THEME.header-bg,
      stroke: (left: THEME.box-border-w + THEME.header-border),
      inset: (
        left: THEME.box-pad-l,
        right: THEME.box-pad-r,
        top: 8pt,
        bottom: 9pt,
      ),
    )[
      #set text(
        font: if is-en { THEME.font-en } else { THEME.font-cn },
        size: if is-en { 9.2pt } else { 9pt },
        fill: THEME.ink-sub,
      )
      #set par(leading: if is-en { 1.02em } else { 1.42em })
      #stack(spacing: if is-en { 12pt } else { 15pt }, ..lines.pos())
    ]
  ]
}

#let bluf-box(lang: "zh", body) = {
  let is-en = lang == "en"
  pad(left: THEME.box-indent, right: THEME.box-indent-end)[
    #block(
      width: 100%,
      breakable: false,
      above: 0pt,
      below: 14pt,
      fill: THEME.bluf-bg,
      stroke: (left: THEME.box-border-w + THEME.navy),
      inset: (
        left: THEME.box-pad-l,
        right: THEME.box-pad-r,
        top: 8.5pt,
        bottom: 9.5pt,
      ),
    )[
      #set text(
        font: if is-en { THEME.font-en } else { THEME.font-cn },
        size: if is-en { 10pt } else { 9.8pt },
        fill: THEME.bluf-ink,
      )
      #set par(leading: if is-en { 1.10em } else { 1.52em })
      #body
    ]
  ]
}

#let tech-box(lang: "zh", title, next-is-tech: false, ..items) = {
  let is-en = lang == "en"
  let title-gap = if is-en { 11pt } else { 13pt }
  let item-gap = if is-en { 13pt } else { 15.5pt }
  pad(left: THEME.box-indent, right: THEME.box-indent-end)[
    #block(
      width: 100%,
      breakable: true,
      // 相邻两暖灰盒之间保持 8–9pt 纯白断口
      above: if is-en { 9pt } else { 8pt },
      below: if next-is-tech { 0pt } else { 14pt },
      fill: THEME.tech-bg,
      stroke: (left: THEME.box-border-w + THEME.tech-border),
      inset: (
        left: THEME.box-pad-l,
        right: THEME.box-pad-r,
        top: 8pt,
        bottom: 9pt,
      ),
    )[
      #block(sticky: true, above: 0pt, below: title-gap)[
        #set text(
          font: if is-en { THEME.font-sans-en } else { THEME.font-sans },
          size: 9pt,
          weight: "bold",
          fill: THEME.tech-title-ink,
        )
        #title
      ]
      #set text(
        font: if is-en { THEME.font-en } else { THEME.font-cn },
        size: if is-en { 9.2pt } else { 9pt },
        fill: THEME.tech-ink,
      )
      #set par(leading: if is-en { 1.02em } else { 1.42em })
      #let arr = items.pos()
      #for (idx, it) in arr.enumerate() {
        block(
          breakable: false,
          above: 0pt,
          below: if idx == arr.len() - 1 { 0pt } else { item-gap },
        )[
          #grid(
            columns: (9.5pt, 1fr),
            column-gutter: 1.5pt,
            _bullet-dot(
              if is-en { 1.35pt } else { 1.40pt },
              if is-en { 2.4pt } else { 1.9pt },
              THEME.tech-ink,
            ),
            it,
          )
        ]
      }
    ]
  ]
}

#let outcome-box(lang: "zh", body) = {
  let is-en = lang == "en"
  pad(left: THEME.box-indent, right: THEME.box-indent-end)[
    #block(
      width: 100%,
      breakable: false,
      above: 10pt,
      below: 14pt,
      fill: THEME.outcome-bg,
      stroke: (left: 2.5pt + THEME.navy-soft),
      inset: (
        left: THEME.box-pad-l,
        right: THEME.box-pad-r,
        top: 7.5pt,
        bottom: 8.5pt,
      ),
    )[
      #set text(
        font: if is-en { THEME.font-en } else { THEME.font-cn },
        size: 9.6pt,
        fill: THEME.outcome-ink,
      )
      #set par(leading: if is-en { 1.05em } else { 1.48em })
      #body
    ]
  ]
}

// ---------- 3. 行内语义徽章与辅助样式（palt 裁边 + bounds 墨迹居中 + baseline: 16%） ----------

#let _inline-badge(fg, bg, font-fam, size-pt, label, is-en: false) = {
  let content = if type(label) == str { label.trim() } else { label }
  box(
    fill: bg,
    inset: (x: if is-en { 3pt } else { 2.5pt }, y: 1.5pt),
    outset: 0pt,
    radius: 1.5pt,
    baseline: 16%,
    {
      set par(justify: false, leading: 0pt)
      set text(
        font: font-fam,
        size: size-pt,
        weight: "bold",
        fill: fg,
        tracking: 0pt,
        top-edge: "bounds",
        bottom-edge: "bounds",
        cjk-latin-spacing: none,
        features: if is-en { () } else { ("palt",) },
      )
      h(0pt, weak: true)
      content
      h(0pt, weak: true)
    },
  )
}

#let badge-red(lang: "zh", in-h2: false, label) = _inline-badge(
  THEME.red, THEME.red-bg,
  if lang == "en" { THEME.font-sans-en } else { THEME.font-sans },
  if lang == "en" { if in-h2 { 9.5pt } else { 8.8pt } } else { 1em },
  label,
  is-en: lang == "en",
)

#let badge-blue(lang: "zh", in-h2: false, label) = _inline-badge(
  THEME.blue, THEME.blue-bg,
  if lang == "en" { THEME.font-sans-en } else { THEME.font-sans },
  if lang == "en" { if in-h2 { 9.5pt } else { 8.8pt } } else { 1em },
  label,
  is-en: lang == "en",
)

#let badge-navy(label) = _inline-badge(THEME.navy, THEME.bluf-bg, THEME.font-sans, 1em, label)
#let badge-slate(label) = _inline-badge(THEME.slate-tag, THEME.slate-tag-bg, THEME.font-sans, 1em, label)

#let kw-navy(body) = text(fill: THEME.navy, weight: "bold")[#body]
#let kw-priority(body) = text(font: THEME.font-sans, fill: THEME.navy-soft, weight: "bold")[#body]
#let sep-bar() = text(fill: THEME.divider, weight: "regular", " | ")
#let en-arrow() = text(font: THEME.font-sans-en, "→")

#let outcome-tag(lang: "zh", label) = text(
  font: if lang == "en" { THEME.font-sans-en } else { THEME.font-sans },
  size: if lang == "en" { 9.1pt } else { 1em },
  weight: "bold",
  fill: THEME.navy,
)[#label]

#let cite-page(lang: "zh", body) = text(
  font: if lang == "en" { THEME.font-sans-en } else { THEME.font-sans },
  size: 8.2pt,
  weight: "regular",
  fill: THEME.muted,
)[#body]

// ---------- 4. 独立双语军语速查 ----------

#let glossary-header(title, subtitle: none) = {
  pagebreak(weak: true)
  block(
    width: 100%,
    sticky: true,
    above: 0pt,
    below: if subtitle != none { 10pt } else { 16pt },
    inset: (bottom: 7.5pt),
    stroke: (bottom: 1.5pt + THEME.navy),
  )[
    #set text(font: THEME.font-cn, size: 13.5pt, weight: "bold", fill: THEME.navy)
    #title
  ]
  if subtitle != none {
    block(sticky: true, above: 0pt, below: 14pt)[
      #set text(font: THEME.font-sans, size: 8.8pt, fill: THEME.muted)
      #set par(leading: 1.25em)
      #subtitle
    ]
  }
}

#let glossary-group(cn-title, en-title) = {
  pad(left: THEME.box-indent, right: THEME.box-indent-end)[
    #block(
      width: 100%,
      sticky: true,
      above: 18pt,
      below: 12pt,
      fill: THEME.bluf-bg,
      stroke: (left: THEME.box-border-w + THEME.navy),
      inset: (left: THEME.box-pad-l, right: THEME.box-pad-r, top: 6pt, bottom: 7pt),
    )[
      #text(font: THEME.font-sans, size: 9.5pt, weight: "bold", fill: THEME.navy)[#cn-title]
      #if en-title != [] and en-title != "" [
        #text(font: THEME.font-sans, size: 9.5pt, fill: THEME.divider, " ｜ ")
        #text(font: THEME.font-en, size: 9.5pt, style: "italic", fill: THEME.navy-soft)[#en-title]
      ]
    ]
  ]
}

#let glossary-entry(en-term, cn-term, page-ref: none, desc) = {
  pad(left: 4pt, right: 2pt)[
    #block(
      width: 100%,
      breakable: false,
      above: 0pt,
      below: 11pt,
      inset: (bottom: 7pt),
      stroke: (bottom: (paint: THEME.glossary-border, thickness: 0.5pt, dash: "dotted")),
    )[
      #set text(font: THEME.font-cn, size: 9.5pt, fill: THEME.ink-sub)
      #set par(leading: 1.45em)
      #text(font: THEME.font-en, size: 9.9pt, weight: "bold", fill: THEME.navy)[#en-term]
      #text(fill: THEME.divider, " / ")
      #text(font: THEME.font-sans, weight: "bold", fill: THEME.ink)[#cn-term]
      #if page-ref != none [ #cite-page(lang: "zh")[#page-ref]]
      #text[：#desc]
    ]
  ]
}

#let glossary-entry-raw(body) = {
  pad(left: 4pt, right: 2pt)[
    #block(
      width: 100%,
      breakable: false,
      above: 0pt,
      below: 11pt,
      inset: (bottom: 7pt),
      stroke: (bottom: (paint: THEME.glossary-border, thickness: 0.5pt, dash: "dotted")),
    )[
      #set text(font: THEME.font-cn, size: 9.5pt, fill: THEME.ink-sub)
      #set par(leading: 1.45em)
      #body
    ]
  ]
}
