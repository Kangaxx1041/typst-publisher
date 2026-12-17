#!/usr/bin/env python3
"""
Osprey 拆书库 · Google Doc → Typst (双皮肤引擎 r3) → PDF 自动巡检与发布引擎
=============================================================================
仅面向 01_单册卡片 生成平板阅读版 PDF（跳过 03_逐章覆盖矩阵）。
支持双皮肤自动路由（零历史回归）：
  - 塔夫特镜像对开主力皮肤 (`v3.0-tufte-spread-r3` → `templates/osprey_tufte_spread.typ`)：
    自动识别含 `[边注｜...]` 协议或 `05`/`06` 章节的新版拆书卡片，渲染为无封面镜像双页
    （奇左偶右 · 9mm 中缝 · 110mm 主文 / 75mm 外栏 · 01–04 非阻塞首行顶齐流式边注 · 3-Pass 确定性收敛）。
  - 麦肯锡智库风历史兼容皮肤 (`v2.9.5-parity-r3` → `templates/osprey_v295.typ`)：
    自动识别存量旧版单栏卡片并保持缓存命中，无需返工历史归档。

三道硬门禁（全通才原子上传至 Drive 的 04_阅读版PDF）：
  Gate 1 (AST 结构)：零表格、零裸 Markdown、中英结构对称、边注协议合法性校验 + 边注超重软预警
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

# 双皮肤模板版本号（微调对应 .typ 模板参数时，递增对应版本号即可自动增量重编）
TEMPLATE_VERSION_TUFTE = "v3.0-tufte-spread-r3"
TEMPLATE_VERSION_LEGACY = "v2.9.5-parity-r3"

ROOT_DIR = Path(__file__).resolve().parent.parent
TUFTE_TEMPLATE_PATH = ROOT_DIR / "templates" / "osprey_tufte_spread.typ"
LEGACY_TEMPLATE_PATH = ROOT_DIR / "templates" / "osprey_v295.typ"
FONTS_DIR = ROOT_DIR / "fonts"
BUILD_DIR = ROOT_DIR / "build"

CJK_RE = re.compile(r"[\u4e00-\u9fff]")
RAW_MD_RE = re.compile(r"\*\*|^#{1,6}\s|\\newpage|\|\s*---+\s*\|")
H1_RE = re.compile(r"^(?:0[1-9]\s|第[一二三四五六]步|Step\s*[1-6])", re.I)
SEC_NUM_RE = re.compile(r"^(0[1-9])\s+(.+)$")
CROSS_ERA_RE = re.compile(r"(?:^04\s|跨时代|Cross-Era|Comparative Cues|Editorial Synthesis)", re.I)
H2_RE = re.compile(
    r"^(?:回合\s*\d+|阶段\s*\d+|第\s*\d+\s*节|切片\s*\d+|[①②③④]|"
    r"Round\s*\d+|Phase\s*\d+|【红方】|【蓝方】|\[RED\]|\[BLUE\]|第三方|Third Party|跨时代)",
    re.I,
)
FACT1_RE = re.compile(r"^(?:书目[：:]|Source\s*:)")
FACT2_RE = re.compile(r"^(?:时空[：:]|Time & Theater\s*:|Theater\s*:)")
FACT3_RE = re.compile(r"^(?:核心量化基准[：:]|Key Benchmarks\s*:)")
BLUF_RE = re.compile(r"^(?:核心认知锚点|Executive Takeaway)")
OUTCOME_RE = re.compile(r"^[↳→▸]?\s*(?:(?:本回合|阶段)?胜负手|(?:Round|Phase)\s+Outcome)[：:]?", re.I)
TECH_TITLE_RE = re.compile(
    r"^[【\[]?(?:关键装备|硬数据快览|视觉与图版坐标|Technical Quick-Reference|Visual & Plate Anchors)",
    re.I,
)
SIDENOTE_RE = re.compile(
    r"^[>＞]?\s*[\[【]\s*(?:边注|Sidenote|Marginalia|图版辅文)\s*[｜\|]\s*([^\]】]+?)[\]】]\s*(.*)$",
    re.I,
)
# Section 06 规格模块头：兼容「模块名（页码）：内联正文」「模块名 · pp. xx」「[规格｜模块名（页码）]」写法
SPEC_GROUP_RE = re.compile(
    r"^[>＞]?\s*(?:[\[【]\s*(?:硬数据|规格|Spec)\s*[｜\|]\s*)?"
    r"([^（\(\[【\]】：:]+?)"
    r"(?:\s*[（\(]([^）\)]+)[）\)])?"
    r"[\]】]?"
    r"(?:\s*[：:]\s*(.*))?$",
    re.I,
)
GLOSSARY_HEAD_RE = re.compile(
    r"^(?:.*核心军语双语速查|.*双语军语速查|Bilingual Tactical Glossary)",
    re.I,
)
GLOSSARY_GROUP_RE = re.compile(r"^[A-D][\.\、]\s+")
GLOSSARY_SUB_RE = re.compile(r"^(?:按[「“]|Categorized\s+by|Grouped\s+by)", re.I)
BOOK_TITLE_EXCL_RE = re.compile(
    r"^\[(?:RED|BLUE|Technical Quick-Reference|Visual & Plate Anchors|边注|Sidenote|Marginalia|图版辅文|硬数据|Spec)\b[^\]]*\]",
    re.I,
)
BOOK_TITLE_RE = re.compile(r"^\[[^\]]+\]\s*\S")


def is_book_title(text: str) -> bool:
    return (not BOOK_TITLE_EXCL_RE.match(text)) and bool(BOOK_TITLE_RE.match(text))


# ==================== 协议自动嗅探（Tufte vs Legacy McKinsey） ====================

def detect_protocol(paragraphs: List[dict]) -> str:
    """自动识别文档属于新版 Tufte 边注协议还是存量 Legacy McKinsey 协议。"""
    force_mode = os.environ.get("FORCE_PROTOCOL", "").strip().lower()
    if force_mode in ("tufte", "legacy"):
        return force_mode

    for p in paragraphs:
        if p["is_list"]:
            continue
        t = p["text"]
        if SIDENOTE_RE.match(t):
            return "tufte"
        if re.match(r"^0[56]\s+", t):
            return "tufte"
    return "legacy"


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
        "font_en": pick(
            ["EB Garamond", "Newsreader", "Newsreader 14pt", "Newsreader 16pt", "Newsreader 24pt"],
            "Newsreader",
        ),
        "font_sans_en": pick(["Inter", "Inter 18pt", "Inter 24pt"], "Inter"),
    }
    print("🔤 已锁定四款白名单字体：", json.dumps(resolved, ensure_ascii=False))
    return resolved


# ==================== Docs JSON 解析 ====================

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
        while raw.endswith("\n") or raw.endswith("\r"):
            raw = raw[:-1]
            bolds.pop()
            italics.pop()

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


# ==================== Gate 1 AST 体检（双协议分流 + Tufte 边注健康度软预警） ====================

def run_gate1_ast_audit(
    doc_title: str, paragraphs: List[dict], table_count: int, protocol: str
) -> Tuple[bool, List[str]]:
    issues: List[str] = []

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
    sidenote_count = 0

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
        if not is_list and SIDENOTE_RE.match(t):
            sidenote_count += 1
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

    if protocol == "tufte":
        if not (
            title_count == 2
            and cn_fact == 3 and en_fact == 3
            and cn_bluf == 1 and en_bluf == 1
            and cn_h1 == en_h1
            and cn_h1 >= 4
        ):
            issues.append(
                f"Tufte中英结构不对称(Title={title_count},Fact={cn_fact}/{en_fact},"
                f"BLUF={cn_bluf}/{en_bluf},H1={cn_h1}/{en_h1})"
            )
        if sidenote_count == 0:
            issues.append("Tufte协议缺少[边注｜...]块")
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


def audit_tufte_sidenote_hygiene(paragraphs: List[dict]) -> List[str]:
    """
    非阻塞式 Tufte 边注健康度巡检（写入 CI 日志与 Step Summary，不误拦存量旧卡编译）：
      - 检查单条 01–04 边注是否超出高度守恒硬上限（中 > 90 字 / 英 > 60 词）或超过挂载正文 85%；
      - 提醒 01–04 节中仍使用块尾多条列表大边注的位置，便于后续精修为 1 对 1 短边注。
    """
    warns: List[str] = []
    title_count = 0
    lang = "zh"
    current_sec = ""
    in_glossary = False
    oversized = 0
    legacy_block_notes = 0

    i = 0
    n = len(paragraphs)
    while i < n:
        p = paragraphs[i]
        t = p["text"]
        if not p["is_list"] and is_book_title(t):
            title_count += 1
            in_glossary = False
            current_sec = ""
            lang = "en" if (title_count >= 2 and not CJK_RE.search(t)) else "zh"
            i += 1
            continue
        if not p["is_list"] and GLOSSARY_HEAD_RE.match(t):
            in_glossary = True
            i += 1
            continue
        if in_glossary:
            i += 1
            continue
        if not p["is_list"] and H1_RE.match(t):
            m_sec = SEC_NUM_RE.match(t)
            current_sec = m_sec.group(1) if m_sec else ""
            i += 1
            continue

        if current_sec in ("01", "02", "03", "04") and (not p["is_list"]):
            m_sn = SIDENOTE_RE.match(t)
            if m_sn:
                inline_rest = m_sn.group(2).strip()
                j = i + 1
                collected_txt = inline_rest
                if not inline_rest:
                    bullet_parts = []
                    while j < n and paragraphs[j]["is_list"]:
                        bullet_parts.append(paragraphs[j]["text"].strip())
                        j += 1
                    collected_txt = " ".join(bullet_parts)
                    if len(bullet_parts) >= 2:
                        legacy_block_notes += 1

                parent_txt = paragraphs[i - 1]["text"] if i > 0 else ""
                if lang == "zh":
                    note_len = len(re.sub(r"\s+", "", collected_txt))
                    parent_len = max(1, len(re.sub(r"\s+", "", parent_txt)))
                    if note_len > 90 or (parent_len >= 40 and note_len > parent_len * 0.85):
                        oversized += 1
                else:
                    note_words = len(re.findall(r"[A-Za-z0-9]+", collected_txt))
                    parent_words = max(1, len(re.findall(r"[A-Za-z0-9]+", parent_txt)))
                    if note_words > 60 or (parent_words >= 25 and note_words > parent_words * 0.85):
                        oversized += 1
                i = j
                continue
        i += 1

    if oversized > 0:
        warns.append(f"边注偏重×{oversized}(建议≤90中/60英或分流06节)")
    if legacy_block_notes > 0:
        warns.append(f"旧版块级列表边注×{legacy_block_notes}")
    return warns


# ==================== 安全转义与文本切分工具（严格区分 Markup 与 String） ====================

TYPST_MARKUP_ESCAPE_MAP = str.maketrans({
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


def escape_typst_markup(s: str) -> str:
    """专用于 Typst 内容块 `[...]` 内的安全转义（严禁用于双引号字符串字面量）。"""
    if "\n" in s or "\v" in s:
        parts = re.split(r"[\n\v]", s)
        return "#linebreak()".join(escape_typst_markup(p) for p in parts)
    out = s.translate(TYPST_MARKUP_ESCAPE_MAP)
    if out and out[0] in ("=", "+", "-"):
        out = "\\" + out
    return out


# 保持旧函数名兼容
escape_typst = escape_typst_markup


def typst_str(s: str) -> str:
    """专用于 Typst 双引号字符串字面量 `"..."`（仅转义 \\, \", \\n, \\r, \\t，彻底杜绝 invalid escape sequence）。"""
    cleaned = s.replace("\v", "\n")
    escaped = (
        cleaned.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\r", "\\r")
        .replace("\n", "\\n")
        .replace("\t", "\\t")
    )
    return f'"{escaped}"'


def split_top_level(s: str, seps: Tuple[str, ...] = ("；", ";")) -> List[str]:
    """按分号切分条目，但忽略全角/半角括号内的分号（避免误切页码或复合参数）。"""
    parts: List[str] = []
    buf: List[str] = []
    depth = 0
    for ch in s:
        if ch in ("(", "（", "[", "【"):
            depth += 1
            buf.append(ch)
        elif ch in (")", "）", "]", "】"):
            depth = max(0, depth - 1)
            buf.append(ch)
        elif depth == 0 and ch in seps:
            seg = "".join(buf).strip()
            if seg:
                parts.append(seg)
            buf = []
        else:
            buf.append(ch)
    tail = "".join(buf).strip()
    if tail:
        parts.append(tail)
    return parts


def render_plain_slice(
    text: str, bold: List[bool], italic: List[bool], s: int, e: int, keep_styles: bool = True
) -> str:
    if s >= e:
        return ""
    if not keep_styles:
        return escape_typst_markup(text[s:e])

    out: List[str] = []
    cur_start = s
    cur_b = bold[s]
    cur_it = italic[s]

    for i in range(s + 1, e + 1):
        changed = (i == e) or (bold[i] != cur_b) or (italic[i] != cur_it)
        if changed:
            seg = escape_typst_markup(text[cur_start:i])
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


# ==================== 塔夫特（Tufte Mirrored Spread r3）AST → Typst 转译器 ====================

def render_tufte_inline(
    text: str,
    bold: List[bool],
    italic: List[bool],
    lang: str,
    keep_styles: bool = True,
    allow_leading_tag: bool = True,
    force_lead_bold: bool = False,
) -> str:
    """将普通段落文本渲染为 Tufte 模板内联标记（支持行首红蓝标签、原生粗斜体与无样式句首小标加粗）。"""
    tokens: List[Tuple[int, int, str]] = []
    occupied = [False] * len(text)

    if allow_leading_tag:
        if lang == "zh":
            m_red = re.match(r"^【(红方[^】]*)】\s*", text)
            m_blue = re.match(r"^【(蓝方[^】]*)】\s*", text)
            if m_red:
                for idx in range(m_red.start(), m_red.end()):
                    occupied[idx] = True
                tokens.append((m_red.start(), m_red.end(), f"#red-tag({typst_str(m_red.group(1))})"))
            elif m_blue:
                for idx in range(m_blue.start(), m_blue.end()):
                    occupied[idx] = True
                tokens.append((m_blue.start(), m_blue.end(), f"#blue-tag({typst_str(m_blue.group(1))})"))
        else:
            m_red = re.match(r"^\[(RED[^\]]*)\]\s*", text, re.I)
            m_blue = re.match(r"^\[(BLUE[^\]]*)\]\s*", text, re.I)
            if m_red:
                for idx in range(m_red.start(), m_red.end()):
                    occupied[idx] = True
                tokens.append((m_red.start(), m_red.end(), f"#red-tag({typst_str(m_red.group(1))})"))
            elif m_blue:
                for idx in range(m_blue.start(), m_blue.end()):
                    occupied[idx] = True
                tokens.append((m_blue.start(), m_blue.end(), f"#blue-tag({typst_str(m_blue.group(1))})"))

    # 仅在源段无原生粗体（或显式要求如 06 节明细）时，启用句首小标题启发式加粗（兼容较长英文参数标签）
    has_native_bold = keep_styles and any(bold)
    if force_lead_bold or (not has_native_bold):
        lead_m = re.match(r"^([^：:，,。.;；\n]{2,52}[：:])(\s*)", text)
        if lead_m and not any(occupied[lead_m.start() : lead_m.end()]):
            for idx in range(lead_m.start(), lead_m.end()):
                occupied[idx] = True
            head_txt = escape_typst_markup(lead_m.group(1))
            trail_ws = lead_m.group(2)
            tokens.append((lead_m.start(), lead_m.end(), f"#strong[{head_txt}]{trail_ws}"))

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


def parse_tufte_masthead_and_anchor(
    title_text: str, fact1: str, fact2: str, fact3: str, bluf_text: str, lang: str
) -> Tuple[str, str, str]:
    """将题头 + 3 行事实 + 核心认知锚点编译为 (#masthead, #core-anchor, series_upper)。"""
    series_m = re.match(r"^\[([^\]]+)\]\s*(.+)$", title_text)
    series_raw = series_m.group(1).strip() if series_m else "OSPREY"
    rest_title = series_m.group(2).strip() if series_m else title_text
    series_upper = f"OSPREY {series_raw.upper().replace('-', ' ')}"

    sep_idx = rest_title.find("｜") if "｜" in rest_title else rest_title.find("|")
    if sep_idx >= 0:
        left_book_en = rest_title[:sep_idx].strip()
        right_topic = rest_title[sep_idx + 1 :].strip()
    else:
        left_book_en = ""
        right_topic = rest_title

    colon_idx = right_topic.find("：") if "：" in right_topic else right_topic.find(":")
    if colon_idx >= 0:
        main_title = right_topic[:colon_idx].strip()
        sub_part = right_topic[colon_idx + 1 :].strip()
    else:
        main_title = right_topic
        sub_part = ""

    f1_segs = [s.strip() for s in re.split(r"\s*[｜\|]\s*", fact1) if s.strip()]
    route_str = ""
    meta1_segs = []
    for seg in f1_segs:
        if re.match(r"^(?:路由|Archetype)[：:]", seg, re.I):
            route_str = re.sub(r"^(?:路由|Archetype)[：:]\s*", "", seg, flags=re.I).strip()
        else:
            meta1_segs.append(seg)

    p_grade_m = re.search(r"\bP[123]\b[^）\)\|]*", fact1)
    p_grade = p_grade_m.group(0).strip() if p_grade_m else ""

    if lang == "zh":
        kicker_parts = [series_upper]
        if route_str:
            kicker_parts.append(route_str)
        if p_grade:
            kicker_parts.append(p_grade)
        kicker = "  ·  ".join(kicker_parts)
        subtitle_arg = typst_str(sub_part) if sub_part else "none"
        en_sub_arg = typst_str(left_book_en) if left_book_en else "none"
    else:
        kicker_parts = ["ENGLISH EDITION", series_upper]
        if route_str:
            kicker_parts.append(route_str.upper())
        kicker = "  ·  ".join(kicker_parts)
        subtitle_arg = "none"
        en_sub_arg = typst_str(sub_part) if sub_part else (
            typst_str(left_book_en) if left_book_en else "none"
        )

    def render_meta_line(raw_line: str) -> str:
        segs = [s.strip() for s in re.split(r"\s*[｜\|]\s*", raw_line) if s.strip()]
        rendered_segs = []
        for seg in segs:
            cm = re.match(r"^([^：:]+[：:])\s*(.*)$", seg)
            if cm:
                rendered_segs.append(
                    f"#strong[{escape_typst_markup(cm.group(1))}]{escape_typst_markup(cm.group(2))}"
                )
            else:
                rendered_segs.append(escape_typst_markup(seg))
        joiner = " ｜ " if lang == "zh" else " | "
        return joiner.join(rendered_segs)

    meta1_typ = render_meta_line(" ｜ ".join(meta1_segs)) if meta1_segs else render_meta_line(fact1)
    meta2_typ = render_meta_line(fact2)

    masthead_call = (
        f"#masthead(\n"
        f"  {typst_str(kicker)},\n"
        f"  {typst_str(main_title)},\n"
        f"  {subtitle_arg},\n"
        f"  {en_sub_arg},\n"
        f"  [{meta1_typ}],\n"
        f"  [{meta2_typ}],\n"
        f")"
    )

    bench_raw = re.sub(r"^(?:核心量化基准[：:]|Key Benchmarks\s*:)\s*", "", fact3, flags=re.I).strip()
    bench_items = [b.strip().lstrip("•·- ") for b in re.split(r"\s+·\s+|\n+", bench_raw) if b.strip()]
    if not bench_items:
        bench_items = [bench_raw]
    bench_tuple = "\n".join(f"    [• {escape_typst_markup(it)}]," for it in bench_items)

    bluf_colon = bluf_text.find("：") if "：" in bluf_text else bluf_text.find(":")
    if bluf_colon >= 0:
        anchor_title = bluf_text[:bluf_colon].strip()
        anchor_body = bluf_text[bluf_colon + 1 :].strip()
    else:
        anchor_title = "核心认知锚点" if lang == "zh" else "Executive Takeaway"
        anchor_body = bluf_text

    bench_heading = "核心量化基准" if lang == "zh" else "Key Benchmarks"
    anchor_call = (
        f"#core-anchor(\n"
        f"  {typst_str(bench_heading)},\n"
        f"  (\n{bench_tuple}\n  ),\n"
        f"  [{escape_typst_markup(anchor_title)}],\n"
        f"  [{escape_typst_markup(anchor_body)}],\n"
        f")"
    )

    return masthead_call, anchor_call, series_upper


def collect_sidenote_items(paragraphs: List[dict], start_idx: int) -> Tuple[str, List[str], int]:
    """
    解析 `[边注｜标题] 内容`：
    - 新版单行内联短边注（inline_rest 为单行且无显式子弹符号）：保持紧凑单段，不再按分号硬拆成多行子弹；
    - 多行内联或含显式子弹符号：按行切分渲染为条目栈；
    - 旧版块级边注（inline_rest 为空）：向后收集紧随的列表项作为边注条目。
    """
    m = SIDENOTE_RE.match(paragraphs[start_idx]["text"])
    assert m is not None
    m_title = m.group(1).strip()
    inline_rest = m.group(2).strip()

    raw_items: List[str] = []
    idx = start_idx + 1
    if inline_rest:
        raw_lines = [ln.strip() for ln in inline_rest.splitlines() if ln.strip()]
        if len(raw_lines) == 1 and not re.match(r"^[•·\-]\s*", raw_lines[0]):
            raw_items.append(raw_lines[0])
        else:
            raw_items.extend(raw_lines)
    else:
        while idx < len(paragraphs) and paragraphs[idx]["is_list"]:
            raw_items.append(paragraphs[idx]["text"].strip())
            idx += 1

    formatted: List[str] = []
    add_bullet = len(raw_items) > 1 or any(it.startswith(("•", "·", "-")) for it in raw_items)
    for it in raw_items:
        clean = re.sub(r"^[•·\-]\s*", "", it).strip()
        if not clean:
            continue
        if add_bullet:
            formatted.append(f"• {escape_typst_markup(clean)}")
        else:
            formatted.append(escape_typst_markup(clean))

    return m_title, formatted, idx


def format_margin_arg(items: List[str]) -> str:
    if not items:
        return "[]"
    if len(items) == 1:
        return f"[{items[0]}]"
    inner = "\n".join(f"    [{it}]," for it in items)
    return f"(\n{inner}\n  )"


def parse_outcome_call(text: str, lang: str, in_tail: bool = False) -> str:
    m = OUTCOME_RE.match(text)
    if m:
        raw_lbl = m.group(0).lstrip("↳→▸ ").rstrip("：:").strip()
        body = text[m.end() :].strip()
    else:
        raw_lbl = "胜负手" if lang == "zh" else "Phase Outcome"
        body = text
    tail_opts = ", above: 0pt, below: 0pt" if in_tail else ""
    return f"outcome({typst_str(raw_lbl)}{tail_opts})[{escape_typst_markup(body)}]"


def transpile_to_tufte_typst(paragraphs: List[dict], template_rel_import: str) -> str:
    """将遵循 Tufte 协议的 Google Doc 段落流编译为确定性 Typst r3 源码。"""
    lines: List[str] = [
        f'#import {typst_str(template_rel_import)}: *',
        "#show: osprey-tufte-doc",
        "",
    ]

    title_count = 0
    lang = "zh"
    edition_open: Optional[str] = None
    in_glossary = False
    current_sec = ""
    book_series_upper = "OSPREY"

    def close_edition():
        nonlocal edition_open
        if edition_open is not None:
            lines.append("]")
            lines.append("")
            edition_open = None

    def open_edition(kind: str):
        nonlocal edition_open
        if edition_open == kind:
            return
        close_edition()
        if kind == "zh":
            lines.append("#zh-edition[")
        elif kind == "en":
            lines.append("#en-edition[")
        elif kind == "glossary":
            lines.append("#glossary-edition[")
        edition_open = kind

    i = 0
    n = len(paragraphs)
    while i < n:
        p = paragraphs[i]
        t = p["text"]
        is_list = p["is_list"]

        # 1) 书名标题（开启中文版或英文版）
        if not is_list and is_book_title(t):
            title_count += 1
            in_glossary = False
            current_sec = ""
            lang = "en" if (title_count >= 2 and not CJK_RE.search(t)) else "zh"
            open_edition(lang)

            # 按正则精准按键归位 3 行事实头（不依赖顺序） + 1 行核心认知锚点
            f1 = f2 = f3 = ""
            j = i + 1
            while j < n and (not paragraphs[j]["is_list"]):
                jt = paragraphs[j]["text"]
                if FACT1_RE.match(jt):
                    f1 = jt
                    j += 1
                elif FACT2_RE.match(jt):
                    f2 = jt
                    j += 1
                elif FACT3_RE.match(jt):
                    f3 = jt
                    j += 1
                else:
                    break

            bluf_txt = ""
            if j < n and (not paragraphs[j]["is_list"]) and BLUF_RE.match(paragraphs[j]["text"]):
                bluf_txt = paragraphs[j]["text"]
                j += 1

            mh_typ, ca_typ, s_upper = parse_tufte_masthead_and_anchor(t, f1, f2, f3, bluf_txt, lang=lang)
            if s_upper and s_upper != "OSPREY":
                book_series_upper = s_upper
            lines.append(mh_typ)
            lines.append("")
            lines.append(ca_typ)
            lines.append("")
            i = j
            continue

        # 2) 独立英文版标记兜底
        if not is_list and (re.match(r"^English Version", t, re.I) or re.match(r"^Source\s*:", t, re.I)):
            lang = "en"
            in_glossary = False
            open_edition("en")

        # 3) 文末双语军语速查
        if not is_list and GLOSSARY_HEAD_RE.match(t):
            in_glossary = True
            current_sec = "glossary"
            lang = "zh"
            open_edition("glossary")

            sep_idx = t.find("｜") if "｜" in t else t.find("|")
            if sep_idx >= 0:
                g_cn = t[:sep_idx].strip()
                g_en = t[sep_idx + 1 :].strip()
            else:
                g_cn, g_en = t, "Bilingual Tactical Glossary"

            sub1 = "按四类核心专题归纳，精准锚定原书页码，供双语精读与跨册合参。"
            sub2 = "左页（奇页）词条居左翼、释义居右；右页（偶页）释义居左、词条居右翼，全本维持统一中轴视觉节奏。"
            if i + 1 < n and (not paragraphs[i + 1]["is_list"]) and GLOSSARY_SUB_RE.match(paragraphs[i + 1]["text"]):
                sub1 = paragraphs[i + 1]["text"]
                i += 1

            g_kicker = f"REFERENCE APPENDIX  ·  BILINGUAL TACTICAL GLOSSARY  ·  {book_series_upper}"
            lines.append(
                f"#masthead(\n"
                f"  {typst_str(g_kicker)},\n"
                f"  {typst_str(g_cn)},\n"
                f"  none,\n"
                f"  {typst_str(g_en + ' · 词条与页码居外侧辅文栏，精确释义居内侧正文栏')},\n"
                f"  [{escape_typst_markup(sub1)}],\n"
                f"  [{escape_typst_markup(sub2)}],\n"
                f")"
            )
            lines.append("")
            i += 1
            continue

        if in_glossary:
            if not is_list and GLOSSARY_GROUP_RE.match(t):
                lines.append(f"#glossary-cat({typst_str(t)})")
                lines.append("")
                i += 1
                continue

            is_last_in_cat = (
                i + 1 >= n
                or ((not paragraphs[i + 1]["is_list"]) and bool(GLOSSARY_GROUP_RE.match(paragraphs[i + 1]["text"])))
            )
            b_rule_arg = ", bottom-rule: false" if is_last_in_cat else ""

            colon_idx = t.find("：") if "：" in t else t.find(":")
            if colon_idx > 0:
                head_raw = t[:colon_idx].strip()
                desc_raw = t[colon_idx + 1 :].strip()
                page_m = re.search(r"\s*[\(（]\s*(pp?\.\s*[^\)）]+)\s*[\)）]\s*$", head_raw)
                page_str = page_m.group(1).strip() if page_m else ""
                head_no_page = head_raw[: page_m.start()].strip() if page_m else head_raw

                parts = [seg.strip() for seg in head_no_page.split(" / ") if seg.strip()]
                cn_idx = next((idx for idx, seg in enumerate(parts) if CJK_RE.search(seg)), -1)
                if cn_idx > 0:
                    term_title = " / ".join(parts[:cn_idx])
                    cn_meaning = " / ".join(parts[cn_idx:])
                else:
                    term_title = head_no_page
                    cn_meaning = ""

                sub_pieces = [x for x in (cn_meaning, page_str) if x]
                sub_line = " · ".join(sub_pieces) if sub_pieces else ""
                lines.append(
                    f"#index-row(\n"
                    f"  {typst_str(term_title)},\n"
                    f"  [{escape_typst_markup(sub_line)}],\n"
                    f"  [{escape_typst_markup(desc_raw)}]{b_rule_arg},\n"
                    f")"
                )
            else:
                lines.append(f'#index-row("", [], [{escape_typst_markup(t)}]{b_rule_arg})')
            i += 1
            continue

        if edition_open is None:
            open_edition(lang)

        # 4) 一级章题（01 .. 06）
        if not is_list and H1_RE.match(t):
            m_sec = SEC_NUM_RE.match(t)
            if m_sec:
                sec_num, sec_title = m_sec.group(1), m_sec.group(2).strip()
            else:
                sec_num, sec_title = "00", t
            current_sec = sec_num
            lines.append(f"#sec-heading({typst_str(sec_num)}, {typst_str(sec_title)})")
            lines.append("")
            i += 1
            continue

        # 5) Section 05：视觉与图版索引（外栏 10pt 与正文等大；支持括号与中点图例/图题剥离）
        if current_sec == "05":
            m_sn = SIDENOTE_RE.match(t)
            if m_sn:
                raw_head = m_sn.group(1).strip()
                desc_txt = m_sn.group(2).strip()
                key_m = re.search(
                    r"(?:\s*·\s*((?:图例见|图题见|Key\s+on|key|caption)[^·]+)$|"
                    r"\s*[（\(]\s*((?:图例见|图题见|key|caption)[^）\)]+)\s*[）\)]$)",
                    raw_head,
                    re.I,
                )
                if key_m:
                    plate_title = raw_head[: key_m.start()].strip()
                    plate_key = (key_m.group(1) or key_m.group(2) or "").strip()
                else:
                    plate_title, plate_key = raw_head, ""
            else:
                clean_t = re.sub(r"^[•·\-]\s*", "", t).strip()
                c_idx = clean_t.find("：") if "：" in clean_t else clean_t.find(":")
                if c_idx > 0:
                    head_part = clean_t[:c_idx].strip()
                    desc_txt = clean_t[c_idx + 1 :].strip()
                else:
                    head_part, desc_txt = clean_t, ""
                km = re.search(r"\s*[（\(]([^）\)]+)[）\)]\s*$", head_part)
                if km:
                    plate_title = head_part[: km.start()].strip()
                    plate_key = km.group(1).strip()
                else:
                    plate_title, plate_key = head_part, ""

            is_last_05 = (
                i + 1 >= n
                or ((not paragraphs[i + 1]["is_list"]) and (
                    bool(H1_RE.match(paragraphs[i + 1]["text"]))
                    or bool(is_book_title(paragraphs[i + 1]["text"]))
                    or bool(GLOSSARY_HEAD_RE.match(paragraphs[i + 1]["text"]))
                ))
            )
            b_rule_arg = ", bottom-rule: false" if is_last_05 else ""
            lines.append(
                f"#plate-row(\n"
                f"  {typst_str(plate_title)},\n"
                f"  [{escape_typst_markup(plate_key)}],\n"
                f"  [{escape_typst_markup(desc_txt)}]{b_rule_arg},\n"
                f")"
            )
            lines.append("")
            i += 1
            continue

        # 6) Section 06：关键装备与硬数据快览（外栏模块名 10pt + 灰字页码副行，正文栏结构化明细）
        if current_sec == "06":
            m_sg = SPEC_GROUP_RE.match(t)
            if m_sg:
                spec_title = m_sg.group(1).strip()
                spec_sub = (m_sg.group(2) or "").strip()
                inline_body = (m_sg.group(3) or "").strip()
            else:
                spec_title, spec_sub, inline_body = t, "", ""
            if not spec_sub:
                dot_m = re.search(r"\s*[·•]\s*(pp?\.\s*.+)$", spec_title, re.I)
                if dot_m:
                    spec_sub = dot_m.group(1).strip()
                    spec_title = spec_title[: dot_m.start()].strip()

            spec_items_raw: List[str] = []
            if inline_body:
                spec_items_raw.extend(split_top_level(inline_body, seps=("；", ";")))

            j = i + 1
            while j < n and paragraphs[j]["is_list"]:
                spec_items_raw.append(paragraphs[j]["text"].strip())
                j += 1

            is_last_06 = (
                j >= n
                or ((not paragraphs[j]["is_list"]) and (
                    bool(H1_RE.match(paragraphs[j]["text"]))
                    or bool(is_book_title(paragraphs[j]["text"]))
                    or bool(GLOSSARY_HEAD_RE.match(paragraphs[j]["text"]))
                ))
            )
            b_rule_arg = ", bottom-rule: false" if is_last_06 else ""

            rendered_specs: List[str] = []
            for item_txt in spec_items_raw:
                clean_it = re.sub(r"^[•·\-]\s*", "", item_txt).strip()
                rendered_specs.append(
                    render_tufte_inline(
                        clean_it,
                        [False] * len(clean_it),
                        [False] * len(clean_it),
                        lang=lang,
                        keep_styles=False,
                        allow_leading_tag=False,
                        force_lead_bold=True,
                    )
                )

            items_arg = format_margin_arg(rendered_specs)
            lines.append(
                f"#spec-row(\n"
                f"  {typst_str(spec_title)},\n"
                f"  [{escape_typst_markup(spec_sub)}],\n"
                f"  {items_arg}{b_rule_arg},\n"
                f")"
            )
            lines.append("")
            i = j
            continue

        # 7) 阵营标题与阶段小标题（01/03 节的【红方】/【蓝方】为阵营标题；02 节内为行内徽标正文）
        is_faction_prefix = bool(re.match(r"^(?:【(?:红方|蓝方)[^】]*】|\[(?:RED|BLUE)[^\]]*\])", t, re.I))
        is_h2_heading = (
            (not is_list)
            and (H2_RE.match(t) or p["named_style"] == "HEADING_2")
            and not (current_sec == "02" and is_faction_prefix)
        )
        if is_h2_heading:
            m_red_h = re.match(r"^【(红方[^】]*)】\s*(.*)$", t)
            m_blue_h = re.match(r"^【(蓝方[^】]*)】\s*(.*)$", t)
            m_en_red_h = re.match(r"^\[(RED[^\]]*)\]\s*(.*)$", t, re.I)
            m_en_blue_h = re.match(r"^\[(BLUE[^\]]*)\]\s*(.*)$", t, re.I)

            if m_red_h:
                rest = m_red_h.group(2).lstrip("｜| ").strip()
                label = f"{m_red_h.group(1)}｜{rest}" if rest else m_red_h.group(1)
                lines.append(f'#faction-heading("red", {typst_str(label)})')
            elif m_blue_h:
                rest = m_blue_h.group(2).lstrip("｜| ").strip()
                label = f"{m_blue_h.group(1)}｜{rest}" if rest else m_blue_h.group(1)
                lines.append(f'#faction-heading("blue", {typst_str(label)})')
            elif m_en_red_h:
                rest = m_en_red_h.group(2).lstrip("|｜ ").strip()
                label = f"{m_en_red_h.group(1)} | {rest}" if rest else m_en_red_h.group(1)
                lines.append(f'#faction-heading("red", {typst_str(label)})')
            elif m_en_blue_h:
                rest = m_en_blue_h.group(2).lstrip("|｜ ").strip()
                label = f"{m_en_blue_h.group(1)} | {rest}" if rest else m_en_blue_h.group(1)
                lines.append(f'#faction-heading("blue", {typst_str(label)})')
            else:
                lines.append(f"#sub-heading({typst_str(t)})")
            lines.append("")
            i += 1
            continue

        # 8) 独立胜负手（自然顺排，不与边注硬绑定）
        if not is_list and OUTCOME_RE.match(t):
            lines.append(f"#{parse_outcome_call(t, lang=lang, in_tail=False)}")
            lines.append("")
            i += 1
            continue

        # 9) 孤立 `[边注｜...]` 防护（绝不将 `[边注｜...]` 裸字印入正文栏）
        if not is_list and SIDENOTE_RE.match(t):
            m_title, m_items, next_i = collect_sidenote_items(paragraphs, i)
            margin_arg = format_margin_arg(m_items)
            lines.append(
                f"#paired-para(\n"
                f"  {typst_str(m_title)},\n"
                f"  {margin_arg},\n"
                f"  [],\n"
                f")"
            )
            lines.append("")
            i = next_i
            continue

        # 10) 普通正文段落（紧邻 `[边注｜...]` 时走非阻塞首行顶齐 `#paired-para`，胜负手独立自然顺排）
        main_rendered = render_tufte_inline(t, p["bold"], p["italic"], lang=lang, keep_styles=True)
        if i + 1 < n and (not paragraphs[i + 1]["is_list"]) and SIDENOTE_RE.match(paragraphs[i + 1]["text"]):
            m_title, m_items, next_i = collect_sidenote_items(paragraphs, i + 1)
            margin_arg = format_margin_arg(m_items)
            lines.append(
                f"#paired-para(\n"
                f"  {typst_str(m_title)},\n"
                f"  {margin_arg},\n"
                f"  [{main_rendered}],\n"
                f")"
            )
            lines.append("")
            i = next_i
            continue

        # 无边注普通正文段
        lines.append(main_rendered)
        lines.append("")
        i += 1

    close_edition()
    return "\n".join(lines).strip() + "\n"


# ==================== Legacy 麦肯锡风（v2.9.5）行内渲染与转译器 ====================

def render_inline_legacy(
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
        add_regex(r"\[RED\]", lambda g: f'#badge-red(lang: "en", in-h2: {h2_flag})[{escape_typst_markup(g)}]')
        add_regex(r"\[BLUE\]", lambda g: f'#badge-blue(lang: "en", in-h2: {h2_flag})[{escape_typst_markup(g)}]')
    else:
        add_regex(r"【红方[^】]*】", lambda g: f'#badge-red(lang: "zh")[{escape_typst_markup(g)}]')
        add_regex(r"【蓝方[^】]*】", lambda g: f'#badge-blue(lang: "zh")[{escape_typst_markup(g)}]')
        add_regex(r"【主承载[^】]*】", lambda g: f"#badge-navy[{escape_typst_markup(g)}]")
        add_regex(r"【辅引[^】]*】", lambda g: f'#badge-blue(lang: "zh")[{escape_typst_markup(g)}]')
        add_regex(r"【战略留白[^】]*】", lambda g: f"#badge-slate[{escape_typst_markup(g)}]")
        add_regex(r"【(?:极高|高|中|低)】", lambda g: f"#kw-priority[{escape_typst_markup(g)}]")

    add_regex(
        r"[↳→]\s*(?:(?:本回合)?胜负手|(?:Round|Phase)\s+Outcome)[：:]?",
        lambda g: f'#outcome-tag(lang: "{lang}")[{escape_typst_markup(g)}]',
    )
    add_regex(
        r"(?:核心认知锚点｜[^：:]+[：:]|Executive Takeaway\s*\|[^:]+:|"
        r"(?:书目|路由|母题|时空|对阵|核心量化基准)[：:]|"
        r"(?:Source|Archetype|Theme|Time & Theater|Forces|Key Benchmarks):)",
        lambda g: f"#kw-navy[{escape_typst_markup(g)}]",
    )

    if lang == "en" and in_cross_era and is_list:
        colon_idx = text.find(":")
        if colon_idx > 0 and not any(occupied[0 : colon_idx + 1]):
            for idx in range(0, colon_idx + 1):
                occupied[idx] = True
            tokens.append((0, colon_idx + 1, f"#kw-navy[{escape_typst_markup(text[:colon_idx + 1])}]"))

    add_regex(
        r"\(\s*pp?\.\s*\d+(?:[–\-]\d+)?(?:\s*,\s*\d+(?:[–\-]\d+)?)*\s*\)",
        lambda g: f'#cite-page(lang: "{lang}")[{escape_typst_markup(g)}]',
    )
    add_regex(
        r"(?:，|,\s*)pp?\.\s*\d+(?:[–\-]\d+)?(?=[）\)])",
        lambda g: f'#cite-page(lang: "{lang}")[{escape_typst_markup(g)}]',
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


def render_glossary_entry_legacy(p: dict) -> str:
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
            page_arg = f"[{escape_typst_markup(page_ref)}]" if page_ref else "none"
            desc_rendered = render_inline_legacy(
                desc_raw,
                [False] * len(desc_raw),
                [False] * len(desc_raw),
                lang="zh",
                keep_styles=False,
            )
            return (
                f"#glossary-entry([{escape_typst_markup(en_term)}], [{escape_typst_markup(cn_term)}], "
                f"page-ref: {page_arg})[{desc_rendered}]"
            )

    fallback = render_inline_legacy(text, p["bold"], p["italic"], lang="zh", keep_styles=True)
    return f"#glossary-entry-raw[{fallback}]"


def transpile_to_legacy_typst(paragraphs: List[dict], template_rel_import: str) -> str:
    lines: List[str] = [
        f'#import {typst_str(template_rel_import)}: *',
        "#show: osprey-doc",
        "",
    ]

    title_count = 0
    lang = "zh"
    edition_open: Optional[str] = None
    in_glossary = False
    in_cross_era = False
    prev_was_h1 = False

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

        if not is_list and is_book_title(t):
            title_count += 1
            in_glossary = False
            in_cross_era = False
            prev_was_h1 = False
            lang = "en" if (title_count >= 2 and not CJK_RE.search(t)) else "zh"
            switch_edition(lang)
            rendered = render_inline_legacy(t, p["bold"], p["italic"], lang=lang, keep_styles=False)
            lines.append(f'  #doc-title(lang: "{lang}")[{rendered}]')
            i += 1
            continue

        if not is_list and (re.match(r"^English Version", t, re.I) or re.match(r"^Source\s*:", t, re.I)):
            lang = "en"
            in_glossary = False
            switch_edition("en")

        if not is_list and GLOSSARY_HEAD_RE.match(t):
            in_glossary = True
            in_cross_era = False
            prev_was_h1 = False
            lang = "zh"
            if edition_open is not None:
                lines.append("]")
                lines.append("")
                edition_open = None
            subtitle_arg = "none"
            if i + 1 < n and (not paragraphs[i + 1]["is_list"]) and GLOSSARY_SUB_RE.match(paragraphs[i + 1]["text"]):
                subtitle_arg = f"[{escape_typst_markup(paragraphs[i + 1]['text'])}]"
                i += 1
            lines.append(f"#glossary-header([{escape_typst_markup(t)}], subtitle: {subtitle_arg})")
            i += 1
            continue

        if in_glossary:
            prev_was_h1 = False
            if not is_list and GLOSSARY_GROUP_RE.match(t):
                sep_idx = t.find("｜") if "｜" in t else t.find("|")
                if sep_idx >= 0:
                    cn_part = t[:sep_idx].strip()
                    en_part = t[sep_idx + 1 :].strip()
                else:
                    cn_part, en_part = t, ""
                lines.append(f"#glossary-group([{escape_typst_markup(cn_part)}], [{escape_typst_markup(en_part)}])")
            else:
                lines.append(render_glossary_entry_legacy(p))
            i += 1
            continue

        if edition_open is None:
            switch_edition(lang)

        if not is_list and (FACT1_RE.match(t) or FACT2_RE.match(t) or FACT3_RE.match(t)):
            prev_was_h1 = False
            fact_args = []
            while i < n and (not paragraphs[i]["is_list"]) and (
                FACT1_RE.match(paragraphs[i]["text"])
                or FACT2_RE.match(paragraphs[i]["text"])
                or FACT3_RE.match(paragraphs[i]["text"])
            ):
                fp = paragraphs[i]
                f_str = render_inline_legacy(
                    fp["text"], fp["bold"], fp["italic"], lang=lang, is_fact=True, keep_styles=True
                )
                fact_args.append(f"[{f_str}]")
                i += 1
            lines.append(f'  #fact-box(lang: "{lang}", ' + ", ".join(fact_args) + ")")
            continue

        if not is_list and BLUF_RE.match(t):
            prev_was_h1 = False
            rendered = render_inline_legacy(t, p["bold"], p["italic"], lang=lang, keep_styles=True)
            lines.append(f'  #bluf-box(lang: "{lang}")[{rendered}]')
            i += 1
            continue

        if not is_list and TECH_TITLE_RE.match(t):
            prev_was_h1 = False
            box_title = escape_typst_markup(t)
            box_items = []
            i += 1
            while i < n:
                nxt = paragraphs[i]
                nt = nxt["text"]
                if nxt["is_list"]:
                    item_str = render_inline_legacy(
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

        if not is_list and H1_RE.match(t):
            in_cross_era = bool(CROSS_ERA_RE.search(t))
            ce_flag = "true" if in_cross_era else "false"
            rendered = render_inline_legacy(t, p["bold"], p["italic"], lang=lang, keep_styles=False)
            lines.append(f'  #sec-h1(lang: "{lang}", cross-era: {ce_flag})[{rendered}]')
            prev_was_h1 = True
            i += 1
            continue

        if not is_list and (H2_RE.match(t) or p["named_style"] == "HEADING_2"):
            after_flag = "true" if prev_was_h1 else "false"
            prev_was_h1 = False
            rendered = render_inline_legacy(t, p["bold"], p["italic"], lang=lang, is_h2=True, keep_styles=False)
            lines.append(f'  #sec-h2(lang: "{lang}", after-h1: {after_flag})[{rendered}]')
            i += 1
            continue

        if OUTCOME_RE.search(t):
            prev_was_h1 = False
            rendered = render_inline_legacy(t, p["bold"], p["italic"], lang=lang, keep_styles=True)
            lines.append(f'  #outcome-box(lang: "{lang}")[{rendered}]')
            i += 1
            continue

        prev_was_h1 = False
        if is_list:
            ce_flag = "true" if in_cross_era else "false"
            rendered = render_inline_legacy(
                t, p["bold"], p["italic"], lang=lang, is_list=True, in_cross_era=in_cross_era, keep_styles=True
            )
            lines.append(f'  #osprey-bullet(lang: "{lang}", cross-era: {ce_flag})[{rendered}]')
        else:
            rendered = render_inline_legacy(t, p["bold"], p["italic"], lang=lang, keep_styles=True)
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
        return False, f"存在编译/字体警告: {stderr[:400]}"
    return True, "0 err / 0 warn"


def run_gate3_pdf_audit(pdf_path: Path, protocol: str = "tufte") -> Tuple[bool, int, str]:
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
        if non_ws < 20:
            blank_pages.append(idx)
        if en_page is None and ("Executive Takeaway" in txt or "Time & Theater:" in txt or "ENGLISH EDITION" in txt):
            en_page = idx
        if glossary_page is None and ("Bilingual Tactical Glossary" in txt or "核心军语双语速查" in txt):
            glossary_page = idx
        if idx == total:
            last_page_chars = non_ws

    if blank_pages:
        return False, total, f"检测到空白页: {blank_pages}"

    skin_tag = "Tufte" if protocol == "tufte" else "v2.9.5"
    anchors = [skin_tag, f"共{total}页"]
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
    force_protocol = os.environ.get("FORCE_PROTOCOL", "").strip().lower()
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
        folder_name = d.get("folderName", "")
        mod_ms = int(d["lastUpdatedMs"])
        ready = bool(d.get("readyForTypst"))

        # 阅读版 PDF 仅保留 01_单册卡片，跳过覆盖矩阵
        if folder_name != "01_单册卡片" or "逐章覆盖与留白矩阵" in name:
            continue

        if target_doc_id and doc_id != target_doc_id:
            continue

        prev = manifest.get(doc_id)
        pdf_still_exists = bool(prev and prev.get("pdfFileId") in existing_pdf_ids)
        prev_ver = prev.get("templateVersion", "") if prev else ""

        allowed_cached_vers = (
            (TEMPLATE_VERSION_TUFTE,)
            if force_protocol == "tufte"
            else (TEMPLATE_VERSION_LEGACY,)
            if force_protocol == "legacy"
            else (TEMPLATE_VERSION_TUFTE, TEMPLATE_VERSION_LEGACY)
        )

        # 快速缓存判断：时间戳未变且命中当前有效模板版本时跳过
        if (
            not force_rebuild
            and pdf_still_exists
            and int(prev.get("sourceModifiedMs", 0)) == mod_ms
            and prev_ver in allowed_cached_vers
        ):
            skipped += 1
            continue

        if not ready and not force_rebuild:
            print(f"⏳ 跳过（等待上游脚本完成清洗）：{name}")
            summary_rows.append(f"| {name} | ⏳ 待上游清洗 | - | - | 跳过 |")
            skipped += 1
            continue

        print(f"\n▶ 开始编译巡检：{name}")
        try:
            doc_resp = bridge.call("get_doc", docId=doc_id)
            paragraphs, table_count = extract_paragraphs(doc_resp["doc"])
            protocol = detect_protocol(paragraphs)
            active_ver = TEMPLATE_VERSION_TUFTE if protocol == "tufte" else TEMPLATE_VERSION_LEGACY
            print(f"  📐 命中排版皮肤：{protocol} ({active_ver})")

            g1_ok, g1_issues = run_gate1_ast_audit(name, paragraphs, table_count, protocol=protocol)
            if not g1_ok:
                msg = "; ".join(g1_issues)
                print(f"❌ Gate 1 拦截 [{name}]：{msg}")
                summary_rows.append(f"| {name} | ❌ {msg} | - | - | 拦截 |")
                failed += 1
                continue

            tufte_warns = audit_tufte_sidenote_hygiene(paragraphs) if protocol == "tufte" else []
            g1_cell = "✅ PASS" if not tufte_warns else f"✅ PASS (⚠️ {'；'.join(tufte_warns)})"
            if tufte_warns:
                print(f"  ⚠️ Tufte 边注健康提示：{'；'.join(tufte_warns)}")

            safe_stem = re.sub(r'[\\/:*?"<>|]+', "_", doc_id)
            typ_path = BUILD_DIR / f"{safe_stem}.typ"
            pdf_path = BUILD_DIR / f"{safe_stem}.pdf"

            if protocol == "tufte":
                typ_src = transpile_to_tufte_typst(paragraphs, "../templates/osprey_tufte_spread.typ")
            else:
                typ_src = transpile_to_legacy_typst(paragraphs, "../templates/osprey_v295.typ")
            typ_path.write_text(typ_src, encoding="utf-8")

            g2_ok, g2_msg = run_gate2_compile(typ_path, pdf_path, fonts)
            if not g2_ok:
                print(f"❌ Gate 2 编译拦截 [{name}]：{g2_msg}")
                summary_rows.append(f"| {name} | {g1_cell} | ❌ {g2_msg} | - | 拦截 |")
                failed += 1
                continue

            g3_ok, page_count, g3_msg = run_gate3_pdf_audit(pdf_path, protocol=protocol)
            if not g3_ok:
                print(f"❌ Gate 3 PDF 拦截 [{name}]：{g3_msg}")
                summary_rows.append(f"| {name} | {g1_cell} | ✅ {g2_msg} | ❌ {g3_msg} | 拦截 |")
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
                templateVersion=active_ver,
                pageCount=page_count,
                auditSummary=g3_msg,
            )
            print(f"✅ 已发布至 04_阅读版PDF：{pdf_filename} ({g3_msg}) → {up.get('pdfUrl')}")
            summary_rows.append(f"| {name} | {g1_cell} | ✅ {g2_msg} | ✅ {g3_msg} | 🚀 已上传 |")
            built += 1

        except Exception as exc:
            print(f"❌ 运行异常 [{name}]：{exc}")
            summary_rows.append(f"| {name} | ❌ 异常 | - | - | {str(exc)[:120]} |")
            failed += 1

    summary_file = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_file:
        with open(summary_file, "a", encoding="utf-8") as sf:
            sf.write(f"### Osprey Typst PDF 自动巡检报告 (`{TEMPLATE_VERSION_TUFTE}` / `{TEMPLATE_VERSION_LEGACY}`)\n\n")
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
