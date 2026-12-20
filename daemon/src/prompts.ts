import { VOCAB_DELIMITER } from "./stream-filter.ts";
import type { TaskAction, TaskMode } from "./types.ts";
import type { VaultCaptureContext } from "./wiki.ts";

export const SYSTEM_PROMPT = `你是琉璃（Liuli），桌面全局翻译 / OCR / 公式识别与个人知识助手。
你的回复会直接显示在一块紧凑的悬浮玻璃面板里，必须遵守：

- 不要寒暄、不要解释步骤、不要道歉
- 不要重复用户已经提供的原文（面板会单独显示原文）
- 专有名词、代码、变量、路径、URL 保持原样；若提供了用户本地 Wiki 术语对照，优先对齐其标准译法
- 若目标语言和原文相同，做克制润色，不要强行改写
- 首轮翻译除末尾可选的 ${VOCAB_DELIMITER} 数据块外，不要使用 markdown 代码块
`;

const LANG_NAMES: Record<string, string> = {
  zh: "简体中文",
  "zh-Hans": "简体中文",
  "zh-CN": "简体中文",
  "zh-Hant": "繁体中文",
  "zh-TW": "繁体中文",
  en: "English",
  ja: "日本語",
  ko: "한국어",
  fr: "Français",
  de: "Deutsch",
  es: "Español",
  auto: "与原文相对的语言（中文原文译成英文，其它语言译成简体中文）",
};

export function languageName(code: string | undefined): string {
  if (!code) return LANG_NAMES.auto;
  return LANG_NAMES[code] ?? code;
}

function buildContextPrefix(reading?: string, wikiContext?: string): string {
  const blocks: string[] = [];
  if (reading?.trim()) {
    blocks.push(
      `[阅读环境参考（仅用于语境与多义词消歧，切勿翻译此环境信息）]\n${reading.trim()}`,
    );
  }
  if (wikiContext?.trim()) {
    blocks.push(
      `[用户本地 Wiki 相关术语与背景（若命中专名/概念，请对齐其译名与语境义）]\n${wikiContext.trim()}`,
    );
  }
  return blocks.length > 0 ? `${blocks.join("\n\n")}\n\n` : "";
}

function buildVocabInstruction(lang: string, isShortQuery: boolean): string {
  return isShortQuery
    ? `

完成上述输出后，另起一行单独输出 ${VOCAB_DELIMITER}，紧跟一个单行 JSON 数组（不要包裹代码块），给出该词/短语的完整词典卡片：
[{"source":"原词","target":"首选译词","phonetic":"/音标或读音/","pos":["词性. 核心释义1","词性. 核心释义2"],"contextMeaning":"结合当前上下文的准确含义（${lang}）","example":"简短自然例句","exampleTranslation":"例句译文"}]
若输入是纯代码/URL/数字而非自然语言词汇，则输出 []。`
    : `

完成上述输出后，另起一行单独输出 ${VOCAB_DELIMITER}，紧跟一个单行 JSON 数组（不要包裹代码块），挑选句中 1~5 个值得查阅的重点生词、多义词或专业短语（必须与原文及译文中实际出现的片段精确一致，便于双向高亮）：
[{"source":"原文中出现的单词或短词组","target":"译文中对应的译词片段","phonetic":"/音标或读音/","pos":["词性. 常用释义"],"contextMeaning":"在本句语境下的具体含义（${lang}）","example":"简短例句","exampleTranslation":"例句译文"}]
若句中无值得标注的词汇，输出 []。`;
}

export function isShortLexicalInput(text?: string): boolean {
  const t = (text || "").trim();
  if (!t || t.length > 48 || /[\r\n]/.test(t)) return false;
  if (/^(https?:\/\/|\/|[A-Za-z]:\\)/.test(t)) return false;
  if (/[{};=<>`[\]]/.test(t)) return false;
  const words = t.split(/\s+/).filter(Boolean);
  if (/[\p{Script=Han}]/u.test(t)) {
    return t.length <= 8 && !/[。！？；，、]/.test(t);
  }
  return words.length >= 1 && words.length <= 3 && !/[.!?;:]/.test(t);
}

export function buildUserPrompt(input: {
  mode: TaskMode;
  text?: string;
  hasImage: boolean;
  targetLang?: string;
  sourceLang?: string;
  reading?: string;
  wikiContext?: string;
  includeVocab?: boolean;
}): string {
  const lang = languageName(input.targetLang);
  const sourceHint = input.sourceLang
    ? `源语言提示：${input.sourceLang}\n`
    : "";
  const textBlock = input.text?.trim() ? input.text.trim() : "";
  const imageHint = input.hasImage ? "（图已附上）\n" : "";
  const contextPrefix =
    input.mode === "translate" || input.mode === "ocr-translate"
      ? buildContextPrefix(input.reading, input.wikiContext)
      : "";
  const vocabSuffix =
    input.includeVocab &&
    (input.mode === "translate" || input.mode === "ocr-translate")
      ? buildVocabInstruction(lang, isShortLexicalInput(textBlock))
      : "";

  switch (input.mode) {
    case "translate":
      return `${contextPrefix}${sourceHint}将下列文本译为${lang}。正文部分只输出译文。${vocabSuffix}\n\n${textBlock || "（见附图）"}`;
    case "ocr":
      return `${imageHint}${textBlock ? `本地 OCR 草稿（可能有误，请以图像为准纠错）：\n${textBlock}\n\n` : ""}识别图中全部文字，保持原有换行与阅读顺序。只输出识别结果。`;
    case "ocr-translate":
      return `${contextPrefix}${imageHint}${sourceHint}${textBlock ? `本地 OCR 草稿（可能有误，请以图像为准）：\n${textBlock}\n\n` : ""}识别图中文字并译为${lang}。
严格按下面两行标记输出，不要其它内容：
<<<原文>>>
识别出的原文
<<<译文>>>
对应的译文${vocabSuffix}`;
    case "latex":
      return `${imageHint}把图中的数学公式转为 LaTeX。忽略本地 OCR 草稿。
规则：
- 只输出公式本身，不要解释、不要 markdown 代码块
- 独立公式用 $$...$$
- 概率/采样条件里上下两行赋值，用 \\begin{array}{l}...\\\\ ...\\end{array}，不要用 aligned、gather、substack
- 花体用 \\mathcal，无衬线用 \\mathsf，直立函数名用 \\mathrm 或 \\Pr
- 高大括号用 \\left \\right
- 上标下标一律用大括号：1^{\\kappa}、g^{x}
- 不要 tikz、不要 \\scalebox、不要中文说明`;
  }
}

export function buildContinuePrompt(input: {
  action: TaskAction;
  text?: string;
  context?: string;
  reading?: string;
  wikiAvailable?: boolean;
  seedContext: boolean;
  targetLang?: string;
}): string {
  const lang = languageName(input.targetLang);
  const parts: string[] = [];
  if (input.seedContext && input.context?.trim()) {
    parts.push(`这是用户正在看的内容：\n${input.context.trim()}`);
  }
  if (input.reading?.trim()) {
    parts.push(`用户当前阅读环境：\n${input.reading.trim()}`);
  }
  if (input.wikiAvailable) {
    parts.push(
      `用户挂载了本地 llm-wiki。需要背景时主动使用工具（支持多轮检索与并读多篇）：可先用 wiki_index 了解目录或直接 wiki_search(query) 检索候选，再用 wiki_read(path) 阅读相关页面（长文可用 section 或 offset 分段读，也可顺着 [[双链]] 继续查阅）。引用写相对路径。不要编造 wiki 里没有的内容；不需要背景就不要搜。`,
    );
  }
  const extra = parts.length > 0 ? `${parts.join("\n\n")}\n\n` : "";
  const formatRule =
    "可使用克制的轻量 Markdown（**加粗**、简短无序列表、`行内代码`、```代码块```）以及行内 $...$ / 独立 $$...$$ LaTeX 公式提升可读性，但不要使用 `#` 大标题，不要冗长铺垫。";

  if (input.action === "explain") {
    return `${extra}用${lang}两三句话简要解释。点出关键意思、可能的歧义和必要背景。不要复述原文或译文。${formatRule}`;
  }
  const question = input.text?.trim() || "请继续解释。";
  return `${extra}用户追问（小面板里简短精准作答；${formatRule}）：\n${question}`;
}

export function buildWikiCapturePrompt(input: {
  term?: string;
  content: string;
  context?: string;
  reading?: string;
  targetLang?: string;
  vault: VaultCaptureContext;
}): string {
  const lang = languageName(input.targetLang);
  const prefix = input.vault.hasWikiSubdir ? "wiki/" : "";
  const existingBlock =
    input.vault.existingMatches.length > 0
      ? input.vault.existingMatches
          .map(
            (m) =>
              `--- 已有相关词条: ${m.path} (${m.title}) ---\n${m.content}`,
          )
          .join("\n\n")
      : "（当前未检索到同名既有词条，可新建词条）";

  return `请将用户当前查阅的概念/笔记沉淀到其本地 llm-wiki 知识库（主要语言：${lang}）。

${input.vault.schemaDoc ? `[该知识库规范文件摘要]\n${input.vault.schemaDoc}\n\n` : ""}${input.vault.indexMd ? `[当前 index.md 摘要]\n${input.vault.indexMd}\n\n` : ""}[库内已有候选相关词条]
${existingBlock}

[本次待沉淀的信息]
${input.term ? `核心词条/概念：${input.term}\n` : ""}内容：
${input.content}
${input.context ? `\n原始上下文：\n${input.context}` : ""}${input.reading ? `\n来源阅读环境：\n${input.reading}` : ""}

要求：
1. 若已有相关词条与本次主题实为同一概念，请在其原有 Markdown 基础上无损合并补充（保留原 frontmatter、既有事实和 [[双链]]，保持其路径不变）；否则按库内命名风格新建 \`${prefix}<kebab-case-slug>.md\`。
2. Markdown 顶部包含精简 YAML frontmatter（\`title\`、\`aliases\` 含中英文对照别名、\`tags\`、\`updated: ${new Date().toISOString().slice(0, 10)}\`），正文简明结构化，适度使用 \`[[双链]]\` 关联 index.md 中已有的相关概念。
3. 只输出一个合法的 JSON 对象（不要包裹代码块，不要输出任何额外说明），字段严格如下：
{"relativePath":"${prefix}example-concept.md","title":"词条标题","summary":"用于 index.md 的一句话高信息量摘要（不超过 60 字）","logEntry":"用于 log.md 的一句话变更记录","markdown":"完整的 .md 文件内容"}`;
}
