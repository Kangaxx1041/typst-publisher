#!/usr/bin/env python3
"""
Osprey 拆书库 · Google Doc → Typst (v2.9.5-Parity) → PDF 自动巡检与发布引擎
=============================================================================
三道硬门禁（全通才原子上传至 Drive 的 04_阅读版PDF）：
  Gate 1 (AST 结构)：零表格、零裸 Markdown、中英结构对称
  Gate 2 (Typst编译)：四字体实检注入、--ignore-system-fonts、零报错零字体回退告警
  Gate 3 (PDF 体检)：零空白页、中/英/军语页码锚点定位、尾页稀疏孤行预警
"""

import base64
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import requests
from pypdf import PdfReader

# 未来微调 Typst 平板参数时，递增此版本号即可自动全库重编
TEMPLATE_VERSION = "v2.9.5-parity-r1"

ROOT_DIR = Path(__file__).resolve().parent.parent
TEMPLATE_PATH = ROOT_DIR / "templates" / "osprey_v295.typ"
FONTS_DIR = ROOT_DIR / "fonts"
BUILD_DIR = ROOT_DIR / "build"

CJK_RE = re.compile(r"[\u4e00-\u9fff]")
RAW_MD_RE = re.compile(r"\*\*|^#{1,6}\s|\\newpage|\|\s*---+\s*\|")
H1_RE = re.compile(r"^(?:0[1-9]\s|第[一二三四五]步|Step\s*[1-5])", re.I)
CROSS_ERA_RE = re.compile(r"(?:^04\s|跨时代|Cross-Era|Comparative Cues|Editorial Synthesis)", re.I)
H2_RE = re.compile(
    r"^(?:回合\s*\d+|阶段\s*\d+|第\s*\d+\s*节|切片\s*\d+|[①②③④]|"
    r"Round\s*\d+|Phase\s*\d+|【红方】|【蓝方】|\[RED\]|\[BLUE\]|第三方|Third Party|跨时代)",
    re.I,
)
FACT1_RE = re.compile(r"^(?:书目[：:]|Source\s*:)")
FACT2_RE = re.compile(r"^(?:时空[：:]|Time & Theater\s*:)")
FACT3_RE = re.compile(r"^(?:核心量化基准[：:]|Key Benchmarks\s*:)")
BLUF_RE = re.compile(r"^(?:核心认知锚点|Executive Takeaway)")
OUTCOME_RE = re.compile(r"[↳→]\s*(?:(?:本回合)?胜负手|(?:Round|Phase)\s+Outcome)")
TECH_TITLE_RE = re.compile(
    r"^[【\[]?(?:关键装备|硬数据快览|视觉与图版坐标|Technical Quick-Reference|Visual & Plate Anchors)",
    re.I,
)
GLOSSARY_HEAD_RE = re.compile(
    r"^(?:.*核心军语双语速查|.*双语军语速查|Bilingual Tactical Glossary)",
    re.I,
)
GLOSSARY_GROUP_RE = re.compile(r"^[A-D][\.\、]\s+")
GLOSSARY_SUB_RE = re.compile(r"^按[「“]")
BOOK_TITLE_EXCL_RE = re.compile(
    r"^\[(?:RED|BLUE|Technical Quick-Reference|Visual & Plate Anchors)\b[^\]]*\]",
    re.I,
)
BOOK_TITLE_RE = re.compile(r"^\[[^\]]+\]\s*\S")


def is_book_title(text: str) -> bool:
    return (not BOOK_TITLE_EXCL_RE.match(text)) and bool(BOOK_TITLE_RE.match(text))


# ==================== GAS Bridge 通信 ====================

class GasBridge:
    def __init__(self, url: str, secret: str):
        self.url = url.strip()
        self.secret = secret.strip()

    def call(self, action: str, **kwargs) -> dict:
        payload = {"secret": self.secret, "action": action, **kwargs}
        resp = requests.post(self.url, json=payload, timeout=180, allow_redirects=True)
        resp.raise_for_status()
        ctype = resp.headers.get("content-type", "")
        if "json" not in ctype.lower():
            snippet = resp.text[:240].replace("\n", " ")
            raise RuntimeError(
                f"GAS Bridge 未返回 JSON（Content-Type={ctype}），请检查 Web 应用权限是否设为「任何人」。返回片段：{snippet}"
            )
        data = resp.json()
        if not data.get("ok"):
            raise RuntimeError(f"GAS Bridge [{action}] 返回错误：{data.get('error')}")
        return data


# ==================== 字体白名单自动实检 ====================

def resolve_installed_fonts() -> Dict[str, str]:
    proc = subprocess.run(
        ["typst", "fonts", "--font-path", str(FONTS_DIR), "--ignore-system-fonts"],
        capture_output=True,
        text=True,
        check=True,
    )
    available = [line.strip() for line in proc.stdout.splitlines() if line.strip()]
    if not available:
        raise RuntimeError(f"在 {FONTS_DIR} 中未检测到任何字体文件！")

    def pick(candidates: List[str], prefix: Optional[str] = None) -> str:
        lower_map = {f.lower(): f for f in available}
        for c in candidates:
            if c.lower() in lower_map:
                return lower_map[c.lower()]
        if prefix:
            for f in available:
                if f.lower().startswith(prefix.lower()):
                    return f
        raise RuntimeError(f"缺少白名单字体 {candidates}；当前已装字体：{available}")

    resolved = {
        "font_cn": pick(["Noto Serif CJK SC", "Noto Serif SC", "Source Han Serif SC"], "Noto Serif"),
        "font_sans": pick(["Noto Sans CJK SC", "Noto Sans SC", "Source Han Sans SC"], "Noto Sans"),
        "font_en": pick(["Newsreader", "Newsreader 14pt", "Newsreader 16pt", "Newsreader 24pt"], "Newsreader"),
        "font_sans_en": pick(["Inter", "Inter 18pt", "Inter 24pt"], "Inter"),
    }
    print("🔤 已锁定四款白名单字体：", json.dumps(resolved, ensure_ascii=False))
    return resolved


# ==================== Docs JSON 解析与 Gate 1 体检 ====================

def extract_paragraphs(api_doc: dict) -> Tuple[List[dict], int]:
    body = (api_doc.get("body") or {}).get("content") or []
    paragraphs: List[dict] = []
    table_count = 0

    for item in body:
        if "table" in item:
            table_count += 1
            continue
        p = item.get("paragraph")
        if not p:
            continue

        elems = p.get("elements") or []
        chars: List[str] = []
        bolds: List[bool] = []
        italics: List[bool] = []

        for el in elems:
            tr = el.get("textRun")
            if not tr:
                continue
            txt = tr.get("content") or ""
            ts = tr.get("textStyle") or {}
            b = bool(ts.get("bold"))
            it = bool(ts.get("italic"))
            for ch in txt:
                chars.append(ch)
                bolds.append(b)
                italics.append(it)

        raw = "".join(chars)
        # 去除段尾换行并同步截断属性掩码
        while raw.endswith("\n") or raw.endswith("\r"):
            raw = raw[:-1]
            bolds.pop()
            italics.pop()

        # 去除首尾空白并同步切片属性掩码
        left = 0
        right = len(raw)
        while left < right and raw[left].isspace():
            left += 1
        while right > left and raw[right - 1].isspace():
            right -= 1

        text = raw[left:right]
        if not text:
            continue

        pstyle = p.get("paragraphStyle") or {}
        paragraphs.append({
            "text": text,
            "bold": bolds[left:right],
            "italic": italics[left:right],
            "is_list": bool(p.get("bullet")),
            "named_style": pstyle.get("namedStyleType", ""),
        })

    return paragraphs, table_count


def run_gate1_ast_audit(doc_title: str, paragraphs: List[dict], table_count: int) -> Tuple[bool, List[str]]:
    issues: List[str] = []
    is_matrix = "逐章覆盖与留白矩阵" in doc_title

    total_chars = sum(len(re.sub(r"\s+", "", p["text"])) for p in paragraphs)
    if total_chars < 200:
        issues.append(f"正文过短({total_chars}字)")
        return False, issues

    if table_count > 0:
        issues.append(f"含{table_count}个表格(违反零表格规范)")

    raw_md_hits = sum(1 for p in paragraphs if RAW_MD_RE.search(p["text"]))
    if raw_md_hits > 0:
        issues.append(f"含{raw_md_hits}处裸Markdown符号")

    title_count = 0
    is_en = False
    in_glossary = False
    cn_h1 = en_h1 = 0
    cn_fact = en_fact = 0
    cn_bluf = en_bluf = 0
    cn_box = en_box = 0

    for p in paragraphs:
        t = p["text"]
        is_list = p["is_list"]
        if not is_list and is_book_title(t):
            title_count += 1
            in_glossary = False
            is_en = title_count >= 2 and not CJK_RE.search(t)
            continue
        if not is_list and (re.match(r"^English Version", t, re.I) or re.match(r"^Source\s*:", t, re.I)):
            is_en = True
            in_glossary = False
        if not is_list and GLOSSARY_HEAD_RE.match(t):
            in_glossary = True
            is_en = False
            continue
        if in_glossary:
            continue
        if not is_list and TECH_TITLE_RE.match(t):
            if is_en:
                en_box += 1
            else:
                cn_box += 1
        elif not is_list and H1_RE.match(t):
            if is_en:
                en_h1 += 1
            else:
                cn_h1 += 1
        elif not is_list and (FACT1_RE.match(t) or FACT2_RE.match(t) or FACT3_RE.match(t)):
            if is_en:
                en_fact += 1
            else:
                cn_fact += 1
        elif not is_list and BLUF_RE.match(t):
            if is_en:
                en_bluf += 1
            else:
                cn_bluf += 1

    if is_matrix:
        if not (title_count >= 1 and cn_fact == 3 and cn_bluf >= 1 and cn_h1 >= 3):
            issues.append(f"矩阵缺项(Title={title_count},Fact={cn_fact},BLUF={cn_bluf},H1={cn_h1})")
    else:
        if not (
            title_count == 2
            and cn_fact == 3 and en_fact == 3
            and cn_bluf == 1 and en_bluf == 1
            and cn_h1 == en_h1
            and cn_box == en_box
        ):
            issues.append(
                f"中英结构不对称(Title={title_count},Fact={cn_fact}/{en_fact},"
                f"BLUF={cn_bluf}/{en_bluf},H1={cn_h1}/{en_h1},WarmBox={cn_box}/{en_box})"
            )

    return len(issues) == 0, issues


# ==================== 安全转义与行内语义渲染 ====================

TYPST_ESCAPE_MAP = str.maketrans({
    "\\": "\\\\",
    "#": "\\#",
    "*": "\\*",
    "_": "\\_",
    "$": "\\$",
    "<": "\\<",
    ">": "\\>",
    "@": "\\@",
    "`": "\\`",
    "[": "\\[",
    "]": "\\]",
    "~": "\\~",
    "/": "\\/",
})


def escape_typst(s: str) -> str:
    # 将段落内软回车转成 #linebreak()，避免破坏单行调用块
    if "\n" in s or "\v" in s:
        parts = re.split(r"[\n\v]", s)
        return "#linebreak()".join(escape_typst(p) for p in parts)
    out = s.translate(TYPST_ESCAPE_MAP)
    if out and out[0] in ("=", "+", "-"):
        out = "\\" + out
    return out


def render_plain_slice(text: str, bold: List[bool], italic: List[bool], s: int, e: int, keep_styles: bool = True) -> str:
    if s >= e:
        return ""
    if not keep_styles:
        return escape_typst(text[s:e])

    out: List[str] = []
    cur_start = s
    cur_b = bold[s]
    cur_it = italic[s]

    for i in range(s + 1, e + 1):
        changed = (i == e) or (bold[i] != cur_b) or (italic[i] != cur_it)
        if changed:
            seg = escape_typst(text[cur_start:i])
            if cur_b and cur_it:
                out.append(f"#strong[#emph[{seg}]]")
            elif cur_b:
                out.append(f"#strong[{seg}]")
            elif cur_it:
                out.append(f"#emph[{seg}]")
            else:
                out.append(seg)
            if i < e:
                cur_start = i
                cur_b = bold[i]
                cur_it = italic[i]
    return "".join(out)


def render_inline_typst(
    text: str,
    bold: List[bool],
    italic: List[bool],
    lang: str,
    is_h2: bool = False,
    is_list: bool = False,
    is_fact: bool = False,
    in_cross_era: bool = False,
    keep_styles: bool = True,
) -> str:
    # 收集行内语义令牌（按优先级去重，绝不重叠）
    tokens: List[Tuple[int, int, str]] = []
    occupied = [False] * len(text)

    def add_regex(pattern: str, builder):
        for m in re.finditer(pattern, text):
            s, e = m.start(), m.end()
            if s >= e or any(occupied[s:e]):
                continue
            for idx in range(s, e):
                occupied[idx] = True
            tokens.append((s, e, builder(m.group(0))))

    h2_flag = "true" if is_h2 else "false"
    if lang == "en":
        add_regex(r"\[RED\]", lambda g: f'#badge-red(lang: "en", in-h2: {h2_flag})[{escape_typst(g)}]')
        add_regex(r"\[BLUE\]", lambda g: f'#badge-blue(lang: "en", in-h2: {h2_flag})[{escape_typst(g)}]')
    else:
        add_regex(r"【红方[^】]*】", lambda g: f'#badge-red(lang: "zh")[{escape_typst(g)}]')
        add_regex(r"【蓝方[^】]*】", lambda g: f'#badge-blue(lang: "zh")[{escape_typst(g)}]')
        add_regex(r"【主承载[^】]*】", lambda g: f"#badge-navy[{escape_typst(g)}]")
        add_regex(r"【辅引[^】]*】", lambda g: f'#badge-blue(lang: "zh")[{escape_typst(g)}]')
        add_regex(r"【战略留白[^】]*】", lambda g: f"#badge-slate[{escape_typst(g)}]")
        add_regex(r"【(?:极高|高|中|低)】", lambda g: f"#kw-priority[{escape_typst(g)}]")

    add_regex(
        r"[↳→]\s*(?:(?:本回合)?胜负手|(?:Round|Phase)\s+Outcome)[：:]?",
        lambda g: f'#outcome-tag(lang: "{lang}")[{escape_typst(g)}]',
    )
    add_regex(
        r"(?:核心认知锚点｜[^：:]+[：:]|Executive Takeaway\s*\|[^:]+:|"
        r"(?:书目|路由|母题|时空|对阵|核心量化基准)[：:]|"
        r"(?:Source|Archetype|Theme|Time & Theater|Forces|Key Benchmarks):)",
        lambda g: f"#kw-navy[{escape_typst(g)}]",
    )

    # 英文 04 跨时代线索条目冒号前海军蓝加粗
    if lang == "en" and in_cross_era and is_list:
        colon_idx = text.find(":")
        if colon_idx > 0 and not any(occupied[0 : colon_idx + 1]):
            for idx in range(0, colon_idx + 1):
                occupied[idx] = True
            tokens.append((0, colon_idx + 1, f"#kw-navy[{escape_typst(text[:colon_idx + 1])}]"))

    # 页码锚点统一 8.2pt 浅灰
    add_regex(
        r"\(\s*pp?\.\s*\d+(?:[–\-]\d+)?(?:\s*,\s*\d+(?:[–\-]\d+)?)*\s*\)",
        lambda g: f'#cite-page(lang: "{lang}")[{escape_typst(g)}]',
    )
    add_regex(
        r"(?:，|,\s*)pp?\.\s*\d+(?:[–\-]\d+)?(?=[）\)])",
        lambda g: f'#cite-page(lang: "{lang}")[{escape_typst(g)}]',
    )

    if lang == "en" and (is_fact or (in_cross_era and is_list)):
        add_regex(r"\s*\|\s*", lambda _g: "#sep-bar()")

    if lang == "en":
        add_regex(r"→", lambda _g: "#en-arrow()")

    tokens.sort(key=lambda x: x[0])

    parts: List[str] = []
    pos = 0
    for s, e, snippet in tokens:
        if s > pos:
            parts.append(render_plain_slice(text, bold, italic, pos, s, keep_styles=keep_styles))
        parts.append(snippet)
        pos = e
    if pos < len(text):
        parts.append(render_plain_slice(text, bold, italic, pos, len(text), keep_styles=keep_styles))

    return "".join(parts)


def render_glossary_entry_typst(p: dict) -> str:
    text = p["text"]
    colon_idx = text.find("：")
    if colon_idx < 0:
        colon_idx = text.find(":")

    if colon_idx > 0:
        head_raw = text[:colon_idx]
        desc_raw = text[colon_idx + 1 :].strip()
        page_m = re.search(r"\s*(\(\s*pp?\.\s*[^)]+\))\s*$", head_raw)
        page_ref = page_m.group(1) if page_m else None
        head_no_page = head_raw[: page_m.start()] if page_m else head_raw

        parts = head_no_page.split(" / ")
        cn_idx = next((idx for idx, seg in enumerate(parts) if CJK_RE.search(seg)), -1)
        if cn_idx > 0:
            en_term = " / ".join(parts[:cn_idx]).strip()
            cn_term = " / ".join(parts[cn_idx:]).strip()
            page_arg = f"[{escape_typst(page_ref)}]" if page_ref else "none"
            desc_rendered = render_inline_typst(
                desc_raw,
                [False] * len(desc_raw),
                [False] * len(desc_raw),
                lang="zh",
                keep_styles=False,
            )
            return (
                f"#glossary-entry([{escape_typst(en_term)}], [{escape_typst(cn_term)}], "
                f"page-ref: {page_arg})[{desc_rendered}]"
            )

    fallback = render_inline_typst(text, p["bold"], p["italic"], lang="zh", keep_styles=True)
    return f"#glossary-entry-raw[{fallback}]"


# ==================== Docs AST → Typst 源码生成 ====================

def transpile_to_typst(paragraphs: List[dict], template_rel_import: str) -> str:
    lines: List[str] = [
        f'#import "{template_rel_import}": *',
        "#show: osprey-doc",
        "",
    ]

    title_count = 0
    lang = "zh"
    edition_open: Optional[str] = None
    in_glossary = False
    in_cross_era = False

    def switch_edition(new_lang: str):
        nonlocal edition_open
        if edition_open == new_lang:
            return
        if edition_open is not None:
            lines.append("]")
            lines.append("")
        lines.append("#en-edition[" if new_lang == "en" else "#zh-edition[")
        edition_open = new_lang

    i = 0
    n = len(paragraphs)
    while i < n:
        p = paragraphs[i]
        t = p["text"]
        is_list = p["is_list"]

        # 1. 文档主标题（触发中文版 / 英文版切换）
        if not is_list and is_book_title(t):
            title_count += 1
            in_glossary = False
            in_cross_era = False
            lang = "en" if (title_count >= 2 and not CJK_RE.search(t)) else "zh"
            switch_edition(lang)
            rendered = render_inline_typst(t, p["bold"], p["italic"], lang=lang, keep_styles=False)
            lines.append(f'  #doc-title(lang: "{lang}")[{rendered}]')
            i += 1
            continue

        if not is_list and (re.match(r"^English Version", t, re.I) or re.match(r"^Source\s*:", t, re.I)):
            lang = "en"
            in_glossary = False
            switch_edition("en")

        # 2. 双语军语速查独立页
        if not is_list and GLOSSARY_HEAD_RE.match(t):
            in_glossary = True
            in_cross_era = False
            lang = "zh"
            if edition_open is not None:
                lines.append("]")
                lines.append("")
                edition_open = None
            subtitle_arg = "none"
            if i + 1 < n and (not paragraphs[i + 1]["is_list"]) and GLOSSARY_SUB_RE.match(paragraphs[i + 1]["text"]):
                subtitle_arg = f"[{escape_typst(paragraphs[i + 1]['text'])}]"
                i += 1
            lines.append(f"#glossary-header([{escape_typst(t)}], subtitle: {subtitle_arg})")
            i += 1
            continue

        if in_glossary:
            if not is_list and GLOSSARY_GROUP_RE.match(t):
                sep_idx = t.find("｜") if "｜" in t else t.find("|")
                if sep_idx >= 0:
                    cn_part = t[:sep_idx].strip()
                    en_part = t[sep_idx + 1 :].strip()
                else:
                    cn_part, en_part = t, ""
                lines.append(f"#glossary-group([{escape_typst(cn_part)}], [{escape_typst(en_part)}])")
            else:
                lines.append(render_glossary_entry_typst(p))
            i += 1
            continue

        if edition_open is None:
            switch_edition(lang)

        # 3. 事实头栏（合并连续 1–3 行 Fact-Header）
        if not is_list and (FACT1_RE.match(t) or FACT2_RE.match(t) or FACT3_RE.match(t)):
            fact_args = []
            while i < n and (not paragraphs[i]["is_list"]) and (
                FACT1_RE.match(paragraphs[i]["text"])
                or FACT2_RE.match(paragraphs[i]["text"])
                or FACT3_RE.match(paragraphs[i]["text"])
            ):
                fp = paragraphs[i]
                f_str = render_inline_typst(
                    fp["text"], fp["bold"], fp["italic"], lang=lang, is_fact=True, keep_styles=True
                )
                fact_args.append(f"[{f_str}]")
                i += 1
            lines.append(f'  #fact-box(lang: "{lang}", ' + ", ".join(fact_args) + ")")
            continue

        # 4. 核心认知锚点 BLUF 框
        if not is_list and BLUF_RE.match(t):
            rendered = render_inline_typst(t, p["bold"], p["italic"], lang=lang, keep_styles=True)
            lines.append(f'  #bluf-box(lang: "{lang}")[{rendered}]')
            i += 1
            continue

        # 5. 暖灰双盒（关键装备快览 / 视觉与图版坐标）
        if not is_list and TECH_TITLE_RE.match(t):
            box_title = escape_typst(t)
            box_items = []
            i += 1
            while i < n:
                nxt = paragraphs[i]
                nt = nxt["text"]
                if nxt["is_list"]:
                    item_str = render_inline_typst(
                        nt, nxt["bold"], nxt["italic"], lang=lang, is_list=True, keep_styles=True
                    )
                    box_items.append(f"[{item_str}]")
                    i += 1
                else:
                    break
            next_is_tech = (i < n) and (not paragraphs[i]["is_list"]) and bool(TECH_TITLE_RE.match(paragraphs[i]["text"]))
            flag = "true" if next_is_tech else "false"
            items_joined = (", " + ", ".join(box_items)) if box_items else ""
            lines.append(f'  #tech-box(lang: "{lang}", [{box_title}], next-is-tech: {flag}{items_joined})')
            continue

        # 6. H1 大节标题
        if not is_list and H1_RE.match(t):
            in_cross_era = bool(CROSS_ERA_RE.search(t))
            ce_flag = "true" if in_cross_era else "false"
            rendered = render_inline_typst(t, p["bold"], p["italic"], lang=lang, keep_styles=False)
            lines.append(f'  #sec-h1(lang: "{lang}", cross-era: {ce_flag})[{rendered}]')
            i += 1
            continue

        # 7. H2 阶段 / 阵营小节标题
        if not is_list and (H2_RE.match(t) or p["named_style"] == "HEADING_2"):
            rendered = render_inline_typst(t, p["bold"], p["italic"], lang=lang, is_h2=True, keep_styles=False)
            lines.append(f'  #sec-h2(lang: "{lang}")[{rendered}]')
            i += 1
            continue

        # 8. 胜负手呼出框
        if OUTCOME_RE.search(t):
            rendered = render_inline_typst(t, p["bold"], p["italic"], lang=lang, keep_styles=True)
            lines.append(f'  #outcome-box(lang: "{lang}")[{rendered}]')
            i += 1
            continue

        # 9. 普通列表项与正文段
        if is_list:
            ce_flag = "true" if in_cross_era else "false"
            rendered = render_inline_typst(
                t, p["bold"], p["italic"], lang=lang, is_list=True, in_cross_era=in_cross_era, keep_styles=True
            )
            lines.append(f'  #osprey-bullet(lang: "{lang}", cross-era: {ce_flag})[{rendered}]')
        else:
            rendered = render_inline_typst(t, p["bold"], p["italic"], lang=lang, keep_styles=True)
            lines.append(f'  #body-par(lang: "{lang}")[{rendered}]')
        i += 1

    if edition_open is not None:
        lines.append("]")

    return "\n".join(lines) + "\n"


# ==================== Gate 2 (Typst 编译) & Gate 3 (PDF 体检) ====================

def run_gate2_compile(typ_path: Path, pdf_path: Path, fonts: Dict[str, str]) -> Tuple[bool, str]:
    cmd = [
        "typst", "compile",
        "--root", str(ROOT_DIR),
        "--font-path", str(FONTS_DIR),
        "--ignore-system-fonts",
        "--input", f"font_cn={fonts['font_cn']}",
        "--input", f"font_en={fonts['font_en']}",
        "--input", f"font_sans={fonts['font_sans']}",
        "--input", f"font_sans_en={fonts['font_sans_en']}",
        str(typ_path),
        str(pdf_path),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    stderr = (proc.stderr or "").strip()
    if proc.returncode != 0:
        return False, f"退出码 {proc.returncode}: {stderr[:400]}"
    if stderr:
        # 零字体回退、零编译告警硬门禁
        return False, f"存在编译/字体警告: {stderr[:400]}"
    return True, "0 err / 0 warn"


def run_gate3_pdf_audit(pdf_path: Path) -> Tuple[bool, int, str]:
    reader = PdfReader(str(pdf_path))
    pages = reader.pages
    total = len(pages)
    if total == 0:
        return False, 0, "PDF 页数为 0"

    blank_pages = []
    en_page = None
    glossary_page = None
    last_page_chars = 0

    for idx, page in enumerate(pages, start=1):
        txt = page.extract_text() or ""
        non_ws = len(re.sub(r"\s+", "", txt))
        # 扣除页脚 "3 / 14" 约 5 个字符，低于 20 字判为空白页
        if non_ws < 20:
            blank_pages.append(idx)
        if en_page is None and ("Executive Takeaway" in txt or "Time & Theater:" in txt):
            en_page = idx
        if glossary_page is None and ("Bilingual Tactical Glossary" in txt or "核心军语双语速查" in txt):
            glossary_page = idx
        if idx == total:
            last_page_chars = non_ws

    if blank_pages:
        return False, total, f"检测到空白页: {blank_pages}"

    anchors = [f"共{total}页"]
    if en_page:
        anchors.append(f"英P{en_page}")
    if glossary_page:
        anchors.append(f"军语P{glossary_page}")
    if total > 1 and last_page_chars < 120:
        anchors.append(f"⚠️尾页稀疏({last_page_chars}字)")

    return True, total, " · ".join(anchors)


# ==================== 主流程 ====================

def main():
    bridge_url = os.environ.get("GAS_BRIDGE_URL", "").strip()
    bridge_secret = os.environ.get("GAS_BRIDGE_SECRET", "").strip()
    force_rebuild = os.environ.get("FORCE_REBUILD", "false").lower() == "true"
    target_doc_id = os.environ.get("TARGET_DOC_ID", "").strip()

    if not bridge_url or not bridge_secret:
        raise RuntimeError("请配置 GitHub Secrets：GAS_BRIDGE_URL 与 GAS_BRIDGE_SECRET")

    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    fonts = resolve_installed_fonts()
    bridge = GasBridge(bridge_url, bridge_secret)

    state = bridge.call("list_state")
    docs = state.get("docs") or []
    manifest = state.get("manifest") or {}
    existing_pdf_ids = state.get("existingPdfIds") or {}

    summary_rows: List[str] = []
    built = skipped = failed = 0

    for d in docs:
        doc_id = d["docId"]
        name = d["name"]
        mod_ms = int(d["lastUpdatedMs"])
        ready = bool(d.get("readyForTypst"))

        if target_doc_id and doc_id != target_doc_id:
            continue

        prev = manifest.get(doc_id)
        pdf_still_exists = bool(prev and prev.get("pdfFileId") in existing_pdf_ids)

        if (
            not force_rebuild
            and pdf_still_exists
            and int(prev.get("sourceModifiedMs", 0)) == mod_ms
            and prev.get("templateVersion") == TEMPLATE_VERSION
        ):
            skipped += 1
            continue

        if not ready and not force_rebuild:
            print(f"⏳ 跳过（等待 v2.9.5-LTS 完成清洗）：{name}")
            summary_rows.append(f"| {name} | ⏳ 待上游清洗 | - | - | 跳过 |")
            skipped += 1
            continue

        print(f"\n▶ 开始编译巡检：{name}")
        try:
            doc_resp = bridge.call("get_doc", docId=doc_id)
            paragraphs, table_count = extract_paragraphs(doc_resp["doc"])

            g1_ok, g1_issues = run_gate1_ast_audit(name, paragraphs, table_count)
            if not g1_ok:
                msg = "; ".join(g1_issues)
                print(f"❌ Gate 1 拦截 [{name}]：{msg}")
                summary_rows.append(f"| {name} | ❌ {msg} | - | - | 拦截 |")
                failed += 1
                continue

            safe_stem = re.sub(r'[\\/:*?"<>|]+', "_", doc_id)
            typ_path = BUILD_DIR / f"{safe_stem}.typ"
            pdf_path = BUILD_DIR / f"{safe_stem}.pdf"

            typ_src = transpile_to_typst(paragraphs, "../templates/osprey_v295.typ")
            typ_path.write_text(typ_src, encoding="utf-8")

            g2_ok, g2_msg = run_gate2_compile(typ_path, pdf_path, fonts)
            if not g2_ok:
                print(f"❌ Gate 2 编译拦截 [{name}]：{g2_msg}")
                summary_rows.append(f"| {name} | ✅ PASS | ❌ {g2_msg} | - | 拦截 |")
                failed += 1
                continue

            g3_ok, page_count, g3_msg = run_gate3_pdf_audit(pdf_path)
            if not g3_ok:
                print(f"❌ Gate 3 PDF 拦截 [{name}]：{g3_msg}")
                summary_rows.append(f"| {name} | ✅ PASS | ✅ {g2_msg} | ❌ {g3_msg} | 拦截 |")
                failed += 1
                continue

            pdf_b64 = base64.b64encode(pdf_path.read_bytes()).decode("ascii")
            pdf_filename = f"{name}.pdf"
            up = bridge.call(
                "upload_pdf",
                docId=doc_id,
                fileName=pdf_filename,
                pdfBase64=pdf_b64,
                sourceModifiedMs=mod_ms,
                templateVersion=TEMPLATE_VERSION,
                pageCount=page_count,
                auditSummary=g3_msg,
            )
            print(f"✅ 已发布至 04_阅读版PDF：{pdf_filename} ({g3_msg}) → {up.get('pdfUrl')}")
            summary_rows.append(f"| {name} | ✅ PASS | ✅ {g2_msg} | ✅ {g3_msg} | 🚀 已上传 |")
            built += 1

        except Exception as exc:
            print(f"❌ 运行异常 [{name}]：{exc}")
            summary_rows.append(f"| {name} | ❌ 异常 | - | - | {str(exc)[:120]} |")
            failed += 1

    # 写入 GitHub Actions 可视化巡检报告
    summary_file = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_file:
        with open(summary_file, "a", encoding="utf-8") as sf:
            sf.write(f"### Osprey Typst PDF 自动巡检报告 (`{TEMPLATE_VERSION}`)\n\n")
            sf.write(f"- 新发布：**{built}** 篇 ｜ 跳过未变更：**{skipped}** 篇 ｜ 门禁拦截/异常：**{failed}** 篇\n\n")
            if summary_rows:
                sf.write("| 文档名 | Gate 1 (AST) | Gate 2 (Typst) | Gate 3 (PDF 锚点) | 结果 |\n")
                sf.write("| :--- | :--- | :--- | :--- | :--- |\n")
                sf.write("\n".join(summary_rows) + "\n")

    print(f"\n================ 巡检汇总：发布 {built} ｜ 跳过 {skipped} ｜ 拦截 {failed} ================")
    if failed > 0:
        sys.exit(1)


if __name__ == "__main__":
    main()
