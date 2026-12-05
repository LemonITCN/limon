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
