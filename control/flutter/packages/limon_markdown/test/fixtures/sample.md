# 磁盘清理报告

这台电脑的系统盘还剩 **42 GB**，比上周少了 *8 GB*。主要占用来自 `~/Library/Caches` 和 ~~旧的~~ 构建目录，详见 [清理说明](https://example.com/clean)。

## 处理步骤

1. 先列出大文件
2. 再按类型分组
   - 缓存：可以直接删
   - 构建产物：保留最近一次
     - `target/`
     - `build/`
3. 最后确认空间

### 待办

- [x] 扫描主目录
- [ ] 清理下载文件夹
- [ ] 清空回收站

> 注意：删除前先确认没有正在运行的编译任务。
>
> - 用 `pgrep cargo` 查看
> - 有的话等它结束

---

| 目录 | 大小 | 文件数 | 说明 |
|:---|---:|:---:|---|
| ~/Library/Caches | 18.2 GB | 120,394 | 各应用缓存，删除后会自动重建，首次打开应用会稍慢 |
| ~/Code/*/target | 12.6 GB | 45,210 | Rust 编译产物 |
| ~/Downloads | 6.1 GB | 892 | 下载文件夹 |
| ~/.gradle | 3.4 GB | 30,112 | Gradle 缓存 |

```python
import os
from pathlib import Path

def dir_size(path: Path) -> int:
    """统计目录大小（字节），跳过无权限的文件。"""
    total = 0
    for root, dirs, files in os.walk(path):
        for name in files:
            try:
                total += os.path.getsize(os.path.join(root, name))
            except OSError:
                pass  # 没有权限或文件已被删除
    return total

print(f"{dir_size(Path.home() / 'Library/Caches') / 1e9:.1f} GB")  # 这一行比较长，用来测试横向滚动不折行
```

空间占用按指数增长估算：$S(t) = S_0 e^{kt}$，其中 $k \approx 0.12$。总量为

$$
\sum_{i=1}^{n} s_i = \int_0^T f(t)\,dt
$$

行内括号写法 \(a^2 + b^2 = c^2\) 也支持。

```bash
du -sh ~/Library/Caches/* | sort -h | tail -5
```

各目录占比：

```svg
<svg xmlns="http://www.w3.org/2000/svg" width="320" height="120" viewBox="0 0 320 120">
  <rect x="10" y="20" width="160" height="24" rx="4" fill="#5AD94C"/>
  <rect x="10" y="52" width="110" height="24" rx="4" fill="#F5A524"/>
  <rect x="10" y="84" width="54" height="24" rx="4" fill="#E5484D"/>
  <circle cx="260" cy="64" r="40" fill="#FFE73C"/>
</svg>
```

```html
<!doctype html>
<html><body><h1>清理完成</h1><p style="color:#5AD94C">释放了 18 GB</p></body></html>
```
