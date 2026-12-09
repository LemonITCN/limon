#!/usr/bin/env python3
"""给鸿蒙分支 Flutter（3.50.0+ohos-0.0.1-pre）的嵌入层 HAR 打 API 22 编译补丁。

这个预览版的嵌入层（flutter_embedding_<模式>.har，ArkTS 源码，随应用一起编译）用到了 API 24 / 26 才有的接口：
  - EmbeddingNodeController.ets：CompetitionStrategy.DEFAULT（API 24，平台视图的输入事件分发）
  - OhosAutoFillHelper.ets：autoFillManager 的 ViewData / FillRequest / requestAutoFill 三参数版等（API 26，系统密码自动填充）
本机的 DevEco Studio 是 HarmonyOS 6.0.2（API 22），编不过。两处在运行时都按设备 API 版本判断（低于 24 / 26 走旧接口或直接失败），
所以只改编译期写法、不改运行逻辑：
  - CompetitionStrategy.DEFAULT 换成它的值 0（调用本来就是 ESObject 动态调用）；
  - 自动填充的两个请求在 API 26 以下本来就直接回失败：去掉 API 26 的类型与调用，只留失败分支。
效果：在 API 26 以下的设备上与原版完全一样；API 26 起的设备上系统密码自动填充不可用（Limon 不用）。
DevEco Studio 升级到带 API 26 的 SDK 后就不需要这个补丁（脚本发现没有可改的地方时什么也不做）。

用法：patch_embedding.py <har> …   原文件备份为 <har>.orig，已打过的跳过（包里有 package/.limon-api22-patch 标记）。
"""
import io
import os
import re
import shutil
import sys
import tarfile

MARK = 'package/.limon-api22-patch'


def patch_node_controller(src: str) -> str:
    return src.replace('CompetitionStrategy.DEFAULT', '0')


def patch_autofill(src: str) -> str:
    src = src.replace('autoFillType: autoFillManager.AutoFillType;', 'autoFillType: number;')
    src = re.sub(
        r'private static toSdkAutoFillType\(value: number\): autoFillManager\.AutoFillType \{\s*return value as autoFillManager\.AutoFillType;\s*\}',
        'private static toSdkAutoFillType(value: number): number {\n    return value;\n  }',
        src)
    src = src.replace('private static toManagerViewData(viewData: OhosViewData): autoFillManager.ViewData {',
                      'private static toManagerViewData(viewData: OhosViewData): AutoFillManagerViewData {')
    src = src.replace('return managerViewData as autoFillManager.ViewData;', 'return managerViewData;')
    src = src.replace('static parseFillResult(viewData: autoFillManager.ViewData): Map<number, string> {',
                      'static parseFillResult(viewData: AutoFillManagerViewData): Map<number, string> {')
    # requestAutoFill：API 26 以下（本机 SDK 能编的全部设备）原本就直接 onFailure(-1)
    src = re.sub(
        r'(static requestAutoFill\(.*?\n  \): void \{\n)(.*?)(\n  static requestAutoSave\()',
        lambda m: m.group(1) + '    // limon：API 22 SDK 编不了 API 26 的自动填充请求，按原版低版本分支处理\n'
        '    OhosAutoFillHelper.logViewDataSummary(viewData, \'requestAutoFill unsupported\');\n'
        '    onFailure(-1);\n  }\n' + m.group(3),
        src, count=1, flags=re.S)
    src = re.sub(
        r'(static requestAutoSave\(.*?\n  \): void \{\n)(.*?)(\n  \}\n\}\s*)$',
        lambda m: m.group(1) + '    // limon：同上，原版低版本分支\n    napiCallback.onFailure();' + m.group(3),
        src, count=1, flags=re.S)
    return src


PATCHES = {
    'package/src/main/ets/embedding/ohos/EmbeddingNodeController.ets': patch_node_controller,
    'package/src/main/ets/plugin/editing/OhosAutoFillHelper.ets': patch_autofill,
}


def patch_har(path: str) -> None:
    with tarfile.open(path, 'r:gz') as t:
        names = t.getnames()
        if MARK in names:
            print(f'已打过补丁：{path}')
            return
        members = [(m, t.extractfile(m).read() if m.isfile() else None) for m in t.getmembers()]
    changed = False
    out = []
    for m, data in members:
        fn = PATCHES.get(m.name)
        if fn is not None and data is not None:
            old = data.decode('utf-8')
            new = fn(old)
            if new != old:
                changed = True
                data = new.encode('utf-8')
                m.size = len(data)
        out.append((m, data))
    if not changed:
        print(f'没有要改的地方（SDK 已够新或嵌入层变了）：{path}')
        return
    for name in PATCHES:
        if name.endswith('OhosAutoFillHelper.ets'):
            d = dict((m.name, x) for m, x in out).get(name)
            if d is not None and b'requestAutoFill(uiContext' in d:
                sys.exit(f'补丁没对上 {name}（嵌入层改了），请更新 control/flutter/ohos/patch_embedding.py')
    if not os.path.exists(path + '.orig'):
        shutil.copy2(path, path + '.orig')
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w:gz') as t:
        for m, data in out:
            t.addfile(m, io.BytesIO(data) if data is not None else None)
        mark = tarfile.TarInfo(MARK)
        note = b'patched by limon control/flutter/ohos/patch_embedding.py for HarmonyOS SDK API 22\n'
        mark.size = len(note)
        t.addfile(mark, io.BytesIO(note))
    with open(path, 'wb') as f:
        f.write(buf.getvalue())
    print(f'已打 API 22 编译补丁：{path}')


if __name__ == '__main__':
    for p in sys.argv[1:]:
        if os.path.isfile(p):
            patch_har(p)
