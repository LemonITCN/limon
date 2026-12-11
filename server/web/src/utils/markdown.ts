// 会话审计里的消息渲染：markdown-it 关闭原始 HTML，输出再经 DOMPurify 清洗。
import MarkdownIt from 'markdown-it'
import DOMPurify from 'dompurify'

const md = new MarkdownIt({ html: false, linkify: true, breaks: true })

// 链接一律新窗口打开并去掉来源
DOMPurify.addHook('afterSanitizeAttributes', (node) => {
  if (node.tagName === 'A') {
    node.setAttribute('target', '_blank')
    node.setAttribute('rel', 'noopener noreferrer')
  }
})

export function renderMarkdown(text: string): string {
  return DOMPurify.sanitize(md.render(text || ''), { FORBID_TAGS: ['style', 'form', 'input', 'img'], FORBID_ATTR: ['style'] })
}

/**
 * 把 markdown 转成纯文本（列表摘要、通知等用），保留换行：
 * 去掉标题井号、粗斜体与删除线、行内代码反引号、引用符号、代码块围栏（保留内容）、表格分隔行；
 * 链接只留文字，图片整个去掉，列表符号改成「· 」。
 */
export function stripMarkdown(text: string): string {
  if (!text) return ''
  const out: string[] = []
  let fence = false
  for (let line of text.replace(/\r\n?/g, '\n').split('\n')) {
    if (/^\s*(```|~~~)/.test(line)) {
      fence = !fence
      continue
    }
    if (fence) {
      out.push(line.replace(/\s+$/, ''))
      continue
    }
    // 分隔线、表格对齐行
    if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) continue
    if (/^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)+\|?\s*$/.test(line) || /^\s*\|\s*:?-+:?\s*\|\s*$/.test(line)) continue
    line = line
      .replace(/^\s{0,3}#{1,6}\s+/, '')
      .replace(/\s+#+\s*$/, '')
      .replace(/^\s*(>\s?)+/, '')
      .replace(/^(\s*)[-*+]\s+\[[ xX]\]\s+/, '$1· ')
      .replace(/^(\s*)[-*+]\s+/, '$1· ')
    // 表格行：去掉首尾竖线，单元格之间留两个空格
    if (/^\s*\|.*\|\s*$/.test(line)) line = line.trim().slice(1, -1).split('|').map((c) => c.trim()).join('  ')
    line = line
      .replace(/!\[[^\]]*\]\([^)]*\)/g, '')
      .replace(/\[([^\]]+)\]\([^)]*\)/g, '$1')
      .replace(/`([^`]+)`/g, '$1')
      .replace(/(\*\*|__)(?=\S)(.+?)(?<=\S)\1/g, '$2')
      .replace(/(^|[^\w*])\*(?=\S)([^*]+?)(?<=\S)\*(?!\w)/g, '$1$2')
      .replace(/(^|[^\w])_(?=\S)([^_]+?)(?<=\S)_(?!\w)/g, '$1$2')
      .replace(/~~(?=\S)(.+?)(?<=\S)~~/g, '$1')
    out.push(line.replace(/\s+$/, ''))
  }
  return out
    .join('\n')
    .replace(/\n{3,}/g, '\n\n')
    .trim()
}
