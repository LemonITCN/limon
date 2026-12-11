// stripMarkdown：通知、执行记录等列表摘要里不出现 Markdown 原文记号。
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/ui/format.dart';

void main() {
  test('标题去掉井号，保留换行', () {
    expect(stripMarkdown('## 同步结果\n共 3 项'), '同步结果\n共 3 项');
    expect(stripMarkdown('# 标题 ##'), '标题');
    expect(stripMarkdown('#不是标题'), '#不是标题');
  });

  test('粗体、斜体、删除线', () {
    expect(stripMarkdown('**重要**：*注意* __也是粗体__ _斜体_ ~~作废~~'), '重要：注意 也是粗体 斜体 作废');
    expect(stripMarkdown('变量 snake_case_name 不动'), '变量 snake_case_name 不动');
    expect(stripMarkdown('2 * 3 * 4'), '2 * 3 * 4');
  });

  test('行内代码去反引号，里面的记号原样保留', () {
    expect(stripMarkdown('运行 `ls **/*.md` 看看'), '运行 ls **/*.md 看看');
    expect(stripMarkdown('``a`b``'), 'a`b');
  });

  test('链接只留文字，图片去掉，自动链接留地址', () {
    expect(stripMarkdown('见 [文档](https://example.com/a) 和 [参考][1]'), '见 文档 和 参考');
    expect(stripMarkdown('截图 ![图](a.png) 完'), '截图  完');
    expect(stripMarkdown('<https://example.com>'), 'https://example.com');
  });

  test('列表符号改成圆点，有序列表保留编号', () {
    expect(stripMarkdown('- 一\n* 二\n+ 三\n  - 子项\n- [x] 已完成\n1. 第一'), '· 一\n· 二\n· 三\n  · 子项\n· 已完成\n1. 第一');
  });

  test('引用符号去掉', () {
    expect(stripMarkdown('> 引用\n>> 嵌套'), '引用\n嵌套');
  });

  test('代码块去掉围栏，内容原样保留', () {
    expect(stripMarkdown('前\n```bash\necho **hi**\n# 注释\n```\n后'), '前\necho **hi**\n# 注释\n后');
    expect(stripMarkdown('~~~\nx\n~~~'), 'x');
  });

  test('表格去掉分隔行与外侧竖线', () {
    expect(stripMarkdown('| 名字 | 数量 |\n| --- | :---: |\n| 苹果 | 3 |'), '名字  数量\n苹果  3');
  });

  test('分隔线去掉，连续空行并成一行，首尾空行去掉', () {
    expect(stripMarkdown('\n\n上\n\n---\n\n下\n\n\n'), '上\n\n下');
  });

  test('转义字符', () {
    expect(stripMarkdown(r'\*不是斜体\* 1\. 项'), '*不是斜体* 1. 项');
  });

  test('纯文本不变', () {
    expect(stripMarkdown('磁盘剩余 42 GB，正常。\n下次 9:00'), '磁盘剩余 42 GB，正常。\n下次 9:00');
  });
}
