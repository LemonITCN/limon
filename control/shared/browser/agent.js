/*
 * Limon 内置浏览器的页面注入脚本（docs/browser.md 5）。
 * 各端在内置浏览器的每个页面 document-start 注入，挂在 window.__limonAgent：
 *   __limonAgent.exec('{"cmd":"snapshot","args":{}}')  -> Promise<string>（JSON：{ok, text, ...}）
 *   __limonAgent.run(json, id)  -> 不返回 Promise 的平台用：结果通过桥接回调送回（见 deliver）
 * 不依赖任何库，ES2018。
 */
(function () {
  'use strict';
  if (window.__limonAgent) return;

  var VERSION = 1;
  var refs = new Map(); // ref -> WeakRef(Element)
  var elRef = new WeakMap(); // Element -> ref
  var seq = 0;
  var logs = [];
  var MAX_LOGS = 200;

  // ---------------- 控制台与错误 ----------------
  function pushLog(level, args) {
    try {
      var text = Array.prototype.map
        .call(args, function (a) {
          if (a instanceof Error) return a.name + ': ' + a.message;
          if (typeof a === 'object') {
            try {
              return JSON.stringify(a).slice(0, 500);
            } catch (e) {
              return String(a);
            }
          }
          return String(a);
        })
        .join(' ');
      logs.push({ level: level, text: text.slice(0, 1000), at: Date.now() });
      if (logs.length > MAX_LOGS) logs.shift();
    } catch (e) {}
  }
  ['log', 'info', 'warn', 'error', 'debug'].forEach(function (lv) {
    var orig = console[lv];
    if (typeof orig !== 'function') return;
    console[lv] = function () {
      pushLog(lv, arguments);
      return orig.apply(console, arguments);
    };
  });
  window.addEventListener('error', function (e) {
    pushLog('error', [e.message + (e.filename ? ' (' + e.filename + ':' + e.lineno + ')' : '')]);
  });
  window.addEventListener('unhandledrejection', function (e) {
    pushLog('error', ['未处理的 Promise 拒绝：' + (e.reason && e.reason.message ? e.reason.message : String(e.reason))]);
  });

  // ---------------- 工具函数 ----------------
  function clip(s, n) {
    s = String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
    return s.length > n ? s.slice(0, n) + '…' : s;
  }
  function q(s) {
    return '"' + String(s).replace(/"/g, '\\"') + '"';
  }
  function styleOf(el) {
    try {
      return el.ownerDocument.defaultView.getComputedStyle(el);
    } catch (e) {
      return null;
    }
  }
  function visible(el) {
    if (!el || !el.isConnected) return false;
    var st = styleOf(el);
    if (!st || st.display === 'none' || st.visibility === 'hidden' || st.visibility === 'collapse' || Number(st.opacity) === 0) return false;
    var r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) {
      // display: contents 等没有盒子但子元素可见
      if (st.display !== 'contents') return false;
    }
    return true;
  }
  var TAG_ROLES = {
    A: 'link', BUTTON: 'button', SELECT: 'combobox', TEXTAREA: 'textbox', H1: 'heading', H2: 'heading', H3: 'heading', H4: 'heading', H5: 'heading', H6: 'heading',
    NAV: 'navigation', MAIN: 'main', HEADER: 'banner', FOOTER: 'contentinfo', ASIDE: 'complementary', FORM: 'form', UL: 'list', OL: 'list', LI: 'listitem',
    TABLE: 'table', TR: 'row', TH: 'columnheader', TD: 'cell', DIALOG: 'dialog', IMG: 'img', SUMMARY: 'button', DETAILS: 'group', OPTION: 'option', LABEL: 'label',
    IFRAME: 'iframe', VIDEO: 'video', AUDIO: 'audio', SECTION: 'region', ARTICLE: 'article', FIELDSET: 'group', P: 'paragraph'
  };
  function roleOf(el) {
    var r = el.getAttribute('role');
    if (r) return r.split(/\s+/)[0];
    var t = el.tagName;
    if (t === 'A') return el.hasAttribute('href') ? 'link' : 'generic';
    if (t === 'INPUT') {
      var ty = (el.getAttribute('type') || 'text').toLowerCase();
      return { checkbox: 'checkbox', radio: 'radio', button: 'button', submit: 'button', reset: 'button', image: 'button', range: 'slider', number: 'spinbutton', search: 'searchbox', file: 'file', hidden: 'hidden', color: 'color' }[ty] || 'textbox';
    }
    if (el.isContentEditable && (!el.parentElement || !el.parentElement.isContentEditable)) return 'textbox';
    return TAG_ROLES[t] || 'generic';
  }
  var INTERACTIVE_ROLES = { link: 1, button: 1, checkbox: 1, radio: 1, textbox: 1, searchbox: 1, combobox: 1, slider: 1, spinbutton: 1, switch: 1, tab: 1, menuitem: 1, menuitemcheckbox: 1, menuitemradio: 1, option: 1, treeitem: 1, file: 1, color: 1 };
  function interactive(el) {
    if (el.disabled) return true; // 也列出来，标 disabled
    var role = roleOf(el);
    if (INTERACTIVE_ROLES[role]) return true;
    if (el.tagName === 'SUMMARY' || el.tagName === 'LABEL' && el.control) return false;
    if (el.hasAttribute('onclick') || el.hasAttribute('tabindex') && el.getAttribute('tabindex') !== '-1') return true;
    var st = styleOf(el);
    if (st && st.cursor === 'pointer') {
      // 只认「指针样式从这里开始」的元素，避免整棵子树都算
      var p = el.parentElement;
      var ps = p && styleOf(p);
      if (!ps || ps.cursor !== 'pointer') return true;
    }
    return false;
  }
  function textOf(el, n) {
    var t = '';
    try {
      t = el.innerText || el.textContent || '';
    } catch (e) {}
    return clip(t, n || 80);
  }
  function nameOf(el) {
    var a = el.getAttribute('aria-label');
    if (a && a.trim()) return clip(a, 80);
    var lb = el.getAttribute('aria-labelledby');
    if (lb) {
      var s = lb
        .split(/\s+/)
        .map(function (id) {
          var x = el.ownerDocument.getElementById(id);
          return x ? textOf(x, 80) : '';
        })
        .join(' ');
      if (s.trim()) return clip(s, 80);
    }
    var t = el.tagName;
    if (t === 'INPUT' || t === 'SELECT' || t === 'TEXTAREA') {
      if (el.labels && el.labels.length) {
        var l = textOf(el.labels[0], 80);
        if (l) return l;
      }
      var ty = (el.getAttribute('type') || '').toLowerCase();
      if ((ty === 'submit' || ty === 'button' || ty === 'reset') && el.value) return clip(el.value, 80);
      if (el.getAttribute('title')) return clip(el.getAttribute('title'), 80);
      if (el.getAttribute('placeholder')) return clip(el.getAttribute('placeholder'), 80);
      if (el.getAttribute('name')) return clip(el.getAttribute('name'), 40);
      return '';
    }
    if (t === 'IMG') return clip(el.getAttribute('alt') || el.getAttribute('title') || '', 80);
    var tx = textOf(el, 80);
    if (tx) return tx;
    if (el.getAttribute('title')) return clip(el.getAttribute('title'), 80);
    var img = el.querySelector && el.querySelector('img[alt]');
    if (img && img.getAttribute('alt')) return clip(img.getAttribute('alt'), 80);
    return '';
  }
  /** 没有名字的图标按钮：从 svg title、class 里的 icon 名推测 */
  function hintOf(el) {
    var svgT = el.querySelector && el.querySelector('svg title');
    if (svgT && svgT.textContent.trim()) return 'icon:' + clip(svgT.textContent, 30);
    var cls = (el.getAttribute('class') || '') + ' ' + Array.prototype.map.call(el.querySelectorAll ? el.querySelectorAll('[class*=icon],i,svg') : [], function (x) {
      return x.getAttribute('class') || '';
    }).join(' ');
    var m = cls.match(/(?:icon|fa|ri|bi|mdi|anticon)[-_]([a-z0-9-]+)/i);
    if (m) return 'icon:' + m[1];
    var tid = el.getAttribute('data-testid') || el.getAttribute('data-test') || el.id;
    if (tid) return 'id:' + clip(tid, 40);
    return '';
  }
  function refFor(el, prefix) {
    var r = elRef.get(el);
    if (r && refs.has(r)) return r;
    r = (prefix || '') + 'e' + ++seq;
    refs.set(r, new WeakRef(el));
    elRef.set(el, r);
    return r;
  }
  function byRef(r) {
    var w = refs.get(String(r || '').trim().replace(/^\[?ref=/, '').replace(/\]$/, ''));
    var el = w && w.deref();
    if (!el || !el.isConnected) return null;
    return el;
  }
  function needEl(r) {
    var el = byRef(r);
    if (!el) throw new Error('元素 ' + r + ' 已失效或不存在，请重新 browser_snapshot');
    return el;
  }
  /** 中心点是不是被别的元素挡住 */
  function covered(el) {
    var r = el.getBoundingClientRect();
    var x = r.left + r.width / 2,
      y = r.top + r.height / 2;
    var vw = el.ownerDocument.defaultView.innerWidth,
      vh = el.ownerDocument.defaultView.innerHeight;
    if (x < 0 || y < 0 || x > vw || y > vh) return null; // 不在视口里，不判断
    var top = el.ownerDocument.elementFromPoint(x, y);
    if (!top || top === el || el.contains(top) || top.contains(el)) return null;
    return top;
  }
  function inViewport(el) {
    var r = el.getBoundingClientRect();
    var w = el.ownerDocument.defaultView;
    return r.bottom > 0 && r.right > 0 && r.top < w.innerHeight && r.left < w.innerWidth;
  }

  // ---------------- 快照 ----------------
  var STRUCT = { heading: 1, navigation: 1, main: 1, form: 1, dialog: 1, list: 1, table: 1, banner: 1, contentinfo: 1, complementary: 1, region: 1, article: 1, alertdialog: 1, alert: 1, tablist: 1, menu: 1, menubar: 1, listbox: 1, tree: 1, grid: 1 };
  var SKIP = { SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, TEMPLATE: 1, HEAD: 1, META: 1, LINK: 1, svg: 1, SVG: 1 };

  function describe(el, role, prefix) {
    var name = nameOf(el);
    var s = role;
    if (name) s += ' ' + q(name);
    else if (INTERACTIVE_ROLES[role] || role === 'generic') {
      var h = hintOf(el);
      if (h) s += ' hint=' + q(h);
    }
    if (role === 'heading') s += ' [level=' + (el.tagName.match(/H(\d)/) ? el.tagName.slice(1) : el.getAttribute('aria-level') || '2') + ']';
    if (INTERACTIVE_ROLES[role] || interactive(el)) s += ' [ref=' + refFor(el, prefix) + ']';
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') s += ' disabled';
    if (role === 'link' && el.href) s += ' url=' + clip(el.href, 200);
    if (role === 'checkbox' || role === 'radio' || role === 'switch') {
      var c = el.checked != null ? el.checked : el.getAttribute('aria-checked') === 'true';
      if (c) s += ' checked';
    }
    if (role === 'textbox' || role === 'searchbox' || role === 'spinbutton' || role === 'slider') {
      var v = el.isContentEditable ? textOf(el, 200) : el.value;
      var ty = (el.getAttribute('type') || '').toLowerCase();
      if (ty === 'password') s += ' password value=' + (v ? '"••••"' : '""');
      else s += ' value=' + q(clip(v || '', 200));
      if (el.getAttribute('placeholder') && name !== clip(el.getAttribute('placeholder'), 80)) s += ' placeholder=' + q(clip(el.getAttribute('placeholder'), 60));
      if (el.required) s += ' required';
    }
    if (el.tagName === 'SELECT') {
      var sel = Array.prototype.filter.call(el.options, function (o) {
        return o.selected;
      }).map(function (o) {
        return clip(o.text, 40);
      });
      s += ' value=' + q(sel.join(','));
      var opts = Array.prototype.slice.call(el.options, 0, 30).map(function (o) {
        return clip(o.text, 30);
      });
      s += ' options=' + opts.join('|') + (el.options.length > 30 ? '|…共' + el.options.length + '项' : '');
    }
    if (el.getAttribute('aria-expanded')) s += ' expanded=' + el.getAttribute('aria-expanded');
    if (el.getAttribute('aria-selected') === 'true') s += ' selected';
    if (!inViewport(el)) s += ' [屏幕外]';
    return s;
  }

  function walk(root, opts) {
    var out = [];
    var prefix = opts.prefix || '';
    var budget = opts.max;
    var used = 0;
    var full = opts.full;
    var truncated = false;
    function push(depth, line) {
      var l = new Array(depth + 1).join('  ') + '- ' + line;
      if (used + l.length > budget) {
        truncated = true;
        return false;
      }
      out.push(l);
      used += l.length + 1;
      return true;
    }
    function rec(node, depth) {
      if (truncated) return;
      if (node.nodeType === 3) {
        if (!full) return;
        var t = clip(node.nodeValue, 300);
        if (t.length > 1 && node.parentElement && visible(node.parentElement)) {
          var pr = roleOf(node.parentElement);
          if (!INTERACTIVE_ROLES[pr] && pr !== 'heading') push(depth, 'text: ' + t);
        }
        return;
      }
      if (node.nodeType !== 1) return;
      var el = node;
      if (SKIP[el.tagName] || el.id === '__limon_hl') return;
      if (el.getAttribute('aria-hidden') === 'true') return;
      var st = styleOf(el);
      if (st && (st.display === 'none' || st.visibility === 'hidden')) return;
      var role = roleOf(el);
      if (el.tagName === 'IFRAME') {
        var doc = null;
        try {
          doc = el.contentDocument;
        } catch (e) {}
        var fn = el.getAttribute('title') || el.getAttribute('name') || '';
        if (doc && doc.body) {
          push(depth, 'iframe' + (fn ? ' ' + q(clip(fn, 60)) : '') + ':');
          var fi = (opts.frameSeq = (opts.frameSeq || 0) + 1);
          var saved = prefix;
          prefix = saved + 'f' + fi;
          rec(doc.body, depth + 1);
          prefix = saved;
        } else push(depth, 'iframe' + (fn ? ' ' + q(clip(fn, 60)) : '') + ' (跨域，内容不可见)');
        return;
      }
      var isInt = (INTERACTIVE_ROLES[role] || interactive(el)) && visible(el);
      var isStruct = STRUCT[role] && visible(el);
      var isImg = full && role === 'img' && visible(el) && nameOf(el);
      var childDepth = depth;
      if (isInt || isImg) {
        var save = prefix;
        if (!push(depth, describe(el, role === 'generic' ? 'clickable' : role, prefix))) return;
        prefix = save;
        // 交互元素内部一般不再展开（按钮里的文字已经是名字），除了容器型的
        if (role !== 'listbox' && role !== 'menu' && role !== 'tablist' && role !== 'tree' && role !== 'grid' && role !== 'dialog') return;
        childDepth = depth + 1;
      } else if (isStruct) {
        if (role === 'heading') {
          push(depth, describe(el, role, prefix));
          return;
        }
        var nm = el.getAttribute('aria-label') || (role === 'dialog' || role === 'alertdialog' ? nameOf(el) : '');
        if (!push(depth, role + (nm ? ' ' + q(clip(nm, 60)) : '') + ':')) return;
        childDepth = depth + 1;
      }
      var kids = el.shadowRoot ? el.shadowRoot.childNodes : el.childNodes;
      for (var i = 0; i < kids.length; i++) rec(kids[i], childDepth);
      if (el.shadowRoot) for (var j = 0; j < el.childNodes.length; j++) rec(el.childNodes[j], childDepth);
    }
    rec(root, 0);
    // 去掉没有内容的结构行（list: 下面什么都没有）
    var res = [];
    for (var k = 0; k < out.length; k++) {
      var line = out[k];
      if (/:\s*$/.test(line)) {
        var ind = line.match(/^ */)[0].length;
        var next = out[k + 1];
        if (!next || next.match(/^ */)[0].length <= ind) continue;
      }
      res.push(line);
    }
    return { text: res.join('\n'), truncated: truncated };
  }

  function header() {
    var u = location.href;
    return '页面：' + clip(document.title || '(无标题)', 120) + ' — ' + (u.length > 300 ? u.slice(0, 300) + '…' : u);
  }

  function snapshot(a) {
    var root = a.ref ? needEl(a.ref) : document.body || document.documentElement;
    var max = Math.min(Math.max(Number(a.max_chars) || (a.full ? 30000 : 12000), 2000), 60000);
    var r = walk(root, { full: !!a.full, max: max });
    var sx = Math.round(window.scrollY),
      total = Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0);
    var pos = '滚动位置 ' + sx + ' / ' + Math.max(0, total - window.innerHeight) + '（视口高 ' + window.innerHeight + '）';
    var t = header() + '\n' + pos + '\n' + (r.text || '(没有可见内容)');
    if (r.truncated) t += '\n…（快照太长已截断：用 ref 参数只看某一块，或 browser_find 找元素）';
    return { ok: true, text: t };
  }

  // ---------------- 查找与文本 ----------------
  function find(a) {
    var needle = String(a.query || '').trim().toLowerCase();
    if (!needle) throw new Error('缺少 query');
    var hits = [];
    function scan(doc, prefix) {
      var all = doc.querySelectorAll('body *');
      for (var i = 0; i < all.length && hits.length < 20; i++) {
        var el = all[i];
        if (SKIP[el.tagName] || !visible(el)) continue;
        var role = roleOf(el);
        var name = nameOf(el);
        var hay = (name + ' ' + (el.getAttribute('placeholder') || '') + ' ' + (el.getAttribute('title') || '') + ' ' + (el.value && typeof el.value === 'string' ? el.value : '')).toLowerCase();
        var isInt = INTERACTIVE_ROLES[role] || interactive(el);
        if (!isInt) {
          // 非交互元素只取「直接含有这段文字」的最内层
          var own = Array.prototype.map.call(el.childNodes, function (n) {
            return n.nodeType === 3 ? n.nodeValue : '';
          }).join('').toLowerCase();
          if (own.indexOf(needle) < 0) continue;
        } else if (hay.indexOf(needle) < 0) continue;
        hits.push(describe(el, isInt ? (role === 'generic' ? 'clickable' : role) : role === 'generic' ? 'text' : role, prefix) + (isInt ? '' : ' [ref=' + refFor(el, prefix) + ']'));
      }
      var frames = doc.querySelectorAll('iframe');
      for (var f = 0; f < frames.length; f++) {
        try {
          if (frames[f].contentDocument) scan(frames[f].contentDocument, prefix + 'f' + (f + 1));
        } catch (e) {}
      }
    }
    scan(document, '');
    return { ok: true, text: hits.length ? '找到 ' + hits.length + ' 个：\n' + hits.join('\n') : '没有找到包含「' + a.query + '」的元素' };
  }

  function text(a) {
    var root = a.ref ? needEl(a.ref) : document.body;
    var t = (root.innerText || root.textContent || '').replace(/\n{3,}/g, '\n\n').trim();
    var start = Math.max(0, Number(a.start) || 0);
    var n = 20000;
    var part = t.slice(start, start + n);
    var s = header() + '\n共 ' + t.length + ' 字' + (start || t.length > n ? '，这是第 ' + (start + 1) + '–' + (start + part.length) + ' 字' : '') + '\n\n' + part;
    if (start + n < t.length) s += '\n\n…（还有 ' + (t.length - start - n) + ' 字，继续读用 start=' + (start + n) + '）';
    return { ok: true, text: s };
  }

  // ---------------- 高亮 ----------------
  function highlight(rect, dot) {
    try {
      var d = document.getElementById('__limon_hl');
      if (!d) {
        d = document.createElement('div');
        d.id = '__limon_hl';
        d.setAttribute('aria-hidden', 'true');
        d.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;border:2px solid #5AD94C;border-radius:6px;box-shadow:0 0 0 4px rgba(90,217,76,.25);transition:opacity .8s;opacity:0;';
        (document.body || document.documentElement).appendChild(d);
      }
      d.style.left = rect.left - 3 + 'px';
      d.style.top = rect.top - 3 + 'px';
      d.style.width = (dot ? 0 : rect.width) + 6 + 'px';
      d.style.height = (dot ? 0 : rect.height) + 6 + 'px';
      d.style.borderRadius = dot ? '50%' : '6px';
      d.style.transition = 'none';
      d.style.opacity = '1';
      void d.offsetWidth;
      d.style.transition = 'opacity .8s';
      setTimeout(function () {
        d.style.opacity = '0';
      }, 400);
    } catch (e) {}
  }
  /** 元素在顶层视口里的矩形（同源 iframe 加上偏移） */
  function topRect(el) {
    var r = el.getBoundingClientRect();
    var x = r.left,
      y = r.top;
    var w = el.ownerDocument.defaultView;
    while (w && w !== window && w.frameElement) {
      var fr = w.frameElement.getBoundingClientRect();
      x += fr.left;
      y += fr.top;
      w = w.parent;
    }
    return { left: x, top: y, width: r.width, height: r.height };
  }

  // ---------------- 动作 ----------------
  function prep(el) {
    try {
      el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
    } catch (e) {
      el.scrollIntoView();
    }
    return el.getBoundingClientRect();
  }
  function mouse(el, type, x, y, extra) {
    var w = el.ownerDocument.defaultView;
    var init = Object.assign({ bubbles: true, cancelable: true, composed: true, view: w, clientX: x, clientY: y, screenX: x, screenY: y, button: 0, buttons: type === 'mousedown' || type === 'pointerdown' ? 1 : 0, pointerId: 1, pointerType: 'mouse', isPrimary: true }, extra || {});
    var Ctor = type.indexOf('pointer') === 0 && w.PointerEvent ? w.PointerEvent : w.MouseEvent;
    return el.dispatchEvent(new Ctor(type, init));
  }
  function label(el) {
    var n = nameOf(el);
    return (elRef.get(el) || '') + (n ? '「' + clip(n, 40) + '」' : '');
  }
  function clickEl(el, a) {
    if (el.disabled) throw new Error('元素 ' + label(el) + ' 是禁用状态，点不了');
    var r = prep(el);
    var x = a.x != null && a.css ? a.x : r.left + r.width / 2;
    var y = a.y != null && a.css ? a.y : r.top + r.height / 2;
    var blocker = covered(el);
    var target = el;
    highlight(topRect(el));
    var right = a.button === 'right';
    var extra = right ? { button: 2 } : {};
    mouse(target, 'pointerover', x, y);
    mouse(target, 'mouseover', x, y);
    mouse(target, 'pointermove', x, y);
    mouse(target, 'mousemove', x, y);
    mouse(target, 'pointerdown', x, y, extra);
    mouse(target, 'mousedown', x, y, extra);
    try {
      if (typeof target.focus === 'function') target.focus({ preventScroll: true });
    } catch (e) {}
    mouse(target, 'pointerup', x, y, extra);
    mouse(target, 'mouseup', x, y, extra);
    if (right) {
      mouse(target, 'contextmenu', x, y, extra);
    } else {
      // 用 el.click() 触发默认行为（链接跳转、表单提交、勾选），它自己会派发 click 事件
      if (typeof target.click === 'function') target.click();
      else mouse(target, 'click', x, y);
      if (a.double) {
        if (typeof target.click === 'function') target.click();
        mouse(target, 'dblclick', x, y, { detail: 2 });
      }
    }
    var msg = (right ? '已右键点击 ' : a.double ? '已双击 ' : '已点击 ') + label(el);
    if (blocker) msg += '（注意：它的中心点被 ' + (nameOf(blocker) ? '「' + clip(nameOf(blocker), 30) + '」' : blocker.tagName.toLowerCase()) + ' 挡住，可能没点到，必要时关掉遮挡的弹窗再试）';
    return msg;
  }
  function click(a) {
    if (a.ref) return { ok: true, text: clickEl(needEl(a.ref), a) };
    if (a.x == null || a.y == null) throw new Error('需要 ref 或坐标 x、y');
    // 坐标是 CSS 像素（原生端已按截图缩放换算）
    var el = document.elementFromPoint(a.x, a.y);
    if (!el) throw new Error('坐标 (' + a.x + ', ' + a.y + ') 处没有元素');
    // 同源 iframe 里继续往下找
    while (el && el.tagName === 'IFRAME') {
      try {
        var fr = el.getBoundingClientRect();
        var inner = el.contentDocument && el.contentDocument.elementFromPoint(a.x - fr.left, a.y - fr.top);
        if (!inner) break;
        a = Object.assign({}, a, { x: a.x - fr.left, y: a.y - fr.top });
        el = inner;
      } catch (e) {
        break;
      }
    }
    highlight({ left: a.x, top: a.y, width: 0, height: 0 }, true);
    return { ok: true, text: clickEl(el, Object.assign({}, a, { css: true })) };
  }
  function nativeSetter(el, value) {
    var proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : el.tagName === 'SELECT' ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
    var desc = Object.getOwnPropertyDescriptor(proto, 'value');
    if (desc && desc.set) desc.set.call(el, value);
    else el.value = value;
  }
  function fire(el, type) {
    var w = el.ownerDocument.defaultView;
    var ev = type === 'input' && w.InputEvent ? new w.InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText' }) : new w.Event(type, { bubbles: true, composed: true });
    el.dispatchEvent(ev);
  }
  function isPassword(el) {
    var ty = (el.getAttribute('type') || '').toLowerCase();
    var ac = (el.getAttribute('autocomplete') || '').toLowerCase();
    return ty === 'password' || ac.indexOf('password') >= 0 || ac === 'one-time-code' || ac.indexOf('cc-') === 0;
  }
  function typeInto(el, value, clear, secret) {
    if (!secret && isPassword(el)) throw new Error('这是密码 / 验证码 / 银行卡输入框，不能由 AI 输入，请让用户在浏览器里自己填写');
    if (el.disabled || el.readOnly) throw new Error('输入框 ' + label(el) + ' 是只读或禁用的');
    prep(el);
    highlight(topRect(el));
    try {
      el.focus({ preventScroll: true });
    } catch (e) {}
    if (el.isContentEditable) {
      if (clear) {
        var rg = el.ownerDocument.createRange();
        rg.selectNodeContents(el);
        var sel = el.ownerDocument.getSelection();
        sel.removeAllRanges();
        sel.addRange(rg);
      }
      if (!el.ownerDocument.execCommand('insertText', false, value)) {
        if (clear) el.textContent = '';
        el.textContent += value;
        fire(el, 'input');
      }
      return;
    }
    if (el.tagName !== 'INPUT' && el.tagName !== 'TEXTAREA') throw new Error('元素 ' + label(el) + ' 不是输入框');
    var v = clear ? value : (el.value || '') + value;
    nativeSetter(el, v);
    fire(el, 'input');
    fire(el, 'change');
  }
  function submitFrom(el) {
    var form = el.form || (el.closest && el.closest('form'));
    key(el, 'Enter', {});
    if (form) {
      setTimeout(function () {
        try {
          if (form.isConnected) {
            if (typeof form.requestSubmit === 'function') form.requestSubmit();
            else form.submit();
          }
        } catch (e) {}
      }, 50);
      return '，并提交了表单';
    }
    return '，并按了回车';
  }
  function type(a) {
    var el = needEl(a.ref);
    typeInto(el, String(a.text == null ? '' : a.text), a.clear !== false);
    var extra = a.submit ? submitFrom(el) : '';
    return { ok: true, text: '已在 ' + label(el) + ' 输入「' + clip(a.text, 60) + '」' + extra };
  }
  function selectEl(el, values) {
    values = (Array.isArray(values) ? values : [values]).map(String);
    if (el.tagName === 'SELECT') {
      var got = [];
      Array.prototype.forEach.call(el.options, function (o) {
        var hit = values.indexOf(o.value) >= 0 || values.indexOf(o.text.trim()) >= 0;
        if (hit) got.push(o.text.trim());
        if (el.multiple || hit) o.selected = hit;
      });
      if (!got.length) throw new Error('下拉框 ' + label(el) + ' 里没有「' + values.join('、') + '」，可选：' + Array.prototype.map.call(el.options, function (o) {
        return o.text.trim();
      }).slice(0, 30).join('|'));
      fire(el, 'input');
      fire(el, 'change');
      return '已在 ' + label(el) + ' 选择「' + got.join('、') + '」';
    }
    // 自定义下拉（role=combobox / listbox）：点开后点选项
    throw new Error(label(el) + ' 不是原生下拉框：先 browser_click 点开，再 browser_snapshot 找到选项点击');
  }
  function select(a) {
    var el = needEl(a.ref);
    prep(el);
    highlight(topRect(el));
    return { ok: true, text: selectEl(el, a.values) };
  }
  function fill(a) {
    var fields = a.fields || [];
    if (!fields.length) throw new Error('fields 为空');
    var done = [];
    fields.forEach(function (f) {
      var el = needEl(f.ref);
      var role = roleOf(el);
      if (role === 'checkbox' || role === 'radio' || role === 'switch') {
        var want = f.value === true || /^(true|1|yes|on|是|勾选|选中)$/i.test(String(f.value));
        var cur = el.checked != null ? el.checked : el.getAttribute('aria-checked') === 'true';
        if (cur !== want) clickEl(el, {});
        done.push(label(el) + (want ? ' 勾选' : ' 取消勾选'));
      } else if (el.tagName === 'SELECT') {
        done.push(selectEl(el, f.value).replace(/^已在 /, ''));
      } else {
        typeInto(el, String(f.value == null ? '' : f.value), true);
        done.push(label(el) + ' = 「' + clip(f.value, 40) + '」');
      }
    });
    return { ok: true, text: '已填写：' + done.join('；') };
  }
  var KEYS = { enter: ['Enter', 13], escape: ['Escape', 27], esc: ['Escape', 27], tab: ['Tab', 9], backspace: ['Backspace', 8], delete: ['Delete', 46], space: [' ', 32], arrowup: ['ArrowUp', 38], arrowdown: ['ArrowDown', 40], arrowleft: ['ArrowLeft', 37], arrowright: ['ArrowRight', 39], home: ['Home', 36], end: ['End', 35], pageup: ['PageUp', 33], pagedown: ['PageDown', 34] };
  function key(el, k, mods) {
    var w = el.ownerDocument.defaultView;
    var info = KEYS[k.toLowerCase()] || [k.length === 1 ? k : k, k.length === 1 ? k.toUpperCase().charCodeAt(0) : 0];
    var init = { key: info[0], code: info[0].length === 1 ? 'Key' + info[0].toUpperCase() : info[0], keyCode: info[1], which: info[1], bubbles: true, cancelable: true, composed: true, ctrlKey: !!mods.ctrl, metaKey: !!mods.meta, shiftKey: !!mods.shift, altKey: !!mods.alt };
    var go = el.dispatchEvent(new w.KeyboardEvent('keydown', init));
    if (go && info[0].length === 1 && !mods.ctrl && !mods.meta) el.dispatchEvent(new w.KeyboardEvent('keypress', init));
    el.dispatchEvent(new w.KeyboardEvent('keyup', init));
    return go;
  }
  function press(a) {
    var spec = String(a.key || '').trim();
    if (!spec) throw new Error('缺少 key');
    var parts = spec.split('+');
    var k = parts.pop();
    var mods = {};
    parts.forEach(function (p) {
      p = p.toLowerCase();
      if (p === 'control' || p === 'ctrl') mods.ctrl = true;
      else if (p === 'meta' || p === 'cmd' || p === 'command') mods.meta = true;
      else if (p === 'shift') mods.shift = true;
      else if (p === 'alt' || p === 'option') mods.alt = true;
    });
    var el = (a.ref && needEl(a.ref)) || document.activeElement || document.body;
    var n = Math.min(Math.max(Number(a.repeat) || 1, 1), 50);
    var extra = '';
    for (var i = 0; i < n; i++) {
      var go = key(el, k, mods);
      var lk = k.toLowerCase();
      if (!go) continue;
      // 默认行为：合成的键盘事件浏览器不会执行，自己补上常用的
      if ((lk === 'a') && (mods.ctrl || mods.meta) && (el.select || el.isContentEditable)) {
        if (el.select) el.select();
        else el.ownerDocument.execCommand('selectAll');
      } else if (lk === 'enter' && (el.tagName === 'INPUT') && el.form && !extra) {
        extra = submitFrom(el).replace('，并按了回车', '');
      } else if (lk === 'tab') {
        var f = Array.prototype.filter.call(document.querySelectorAll('a[href],button,input,select,textarea,[tabindex]:not([tabindex="-1"]),[contenteditable]'), visible);
        var idx = f.indexOf(document.activeElement);
        var nx = f[(idx + (mods.shift ? -1 : 1) + f.length) % f.length];
        if (nx) nx.focus();
        el = document.activeElement || el;
      } else if (lk === 'backspace' && (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA') && !isPassword(el)) {
        nativeSetter(el, (el.value || '').slice(0, -1));
        fire(el, 'input');
      } else if (lk === 'escape') {
        // 交给页面处理
      } else if ((lk === 'pagedown' || lk === 'pageup' || lk === 'home' || lk === 'end' || lk === 'arrowdown' || lk === 'arrowup') && (el === document.body || el === document.documentElement)) {
        var dy = { pagedown: innerHeight * 0.9, pageup: -innerHeight * 0.9, arrowdown: 60, arrowup: -60 }[lk];
        if (lk === 'home') window.scrollTo(0, 0);
        else if (lk === 'end') window.scrollTo(0, document.documentElement.scrollHeight);
        else window.scrollBy(0, dy);
      }
    }
    return { ok: true, text: '已按 ' + spec + (n > 1 ? ' ×' + n : '') + (el !== document.body ? '（焦点在 ' + (label(el) || el.tagName.toLowerCase()) + '）' : '') + extra };
  }
  function scrollable(el) {
    while (el && el !== document.body && el !== document.documentElement) {
      var st = styleOf(el);
      if (st && /(auto|scroll)/.test(st.overflowY + st.overflowX) && (el.scrollHeight > el.clientHeight + 2 || el.scrollWidth > el.clientWidth + 2)) return el;
      el = el.parentElement;
    }
    return null;
  }
  function scroll(a) {
    if (a.ref && !a.direction) {
      var el = needEl(a.ref);
      prep(el);
      highlight(topRect(el));
      return { ok: true, text: '已滚动到 ' + label(el) };
    }
    var dir = String(a.direction || 'down');
    var amount = Math.min(Math.max(Number(a.amount) || 1, 0.1), 20);
    var target = a.ref ? scrollable(needEl(a.ref)) || needEl(a.ref) : null;
    // 页面本身不能滚、但中间有个大的滚动容器（很多网页应用如此）
    if (!target && document.documentElement.scrollHeight <= innerHeight + 2) {
      var c = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
      target = scrollable(c);
    }
    var h = target ? target.clientHeight : innerHeight,
      w = target ? target.clientWidth : innerWidth;
    var dx = dir === 'left' ? -w * 0.9 * amount : dir === 'right' ? w * 0.9 * amount : 0;
    var dy = dir === 'up' ? -h * 0.9 * amount : dir === 'down' ? h * 0.9 * amount : 0;
    var before = target ? target.scrollTop : scrollY;
    if (target) target.scrollBy({ left: dx, top: dy, behavior: 'instant' });
    else window.scrollBy({ left: dx, top: dy, behavior: 'instant' });
    var after = target ? target.scrollTop : scrollY;
    var max = target ? target.scrollHeight - target.clientHeight : document.documentElement.scrollHeight - innerHeight;
    var t = '已向' + { up: '上', down: '下', left: '左', right: '右' }[dir] + '滚动' + (target ? '（' + (label(target) || '滚动区域') + '）' : '') + '，位置 ' + Math.round(after) + ' / ' + Math.round(Math.max(0, max));
    if (dy && Math.abs(after - before) < 2) t += '（已经到头了）';
    return { ok: true, text: t };
  }
  function hover(a) {
    var el, x, y;
    if (a.ref) {
      el = needEl(a.ref);
      var r = prep(el);
      x = r.left + r.width / 2;
      y = r.top + r.height / 2;
    } else {
      x = a.x;
      y = a.y;
      el = document.elementFromPoint(x, y);
      if (!el) throw new Error('坐标处没有元素');
    }
    highlight(topRect(el));
    ['pointerover', 'pointerenter', 'mouseover', 'mouseenter', 'pointermove', 'mousemove'].forEach(function (t) {
      mouse(el, t, x, y, t.indexOf('enter') > 0 ? { bubbles: false } : {});
    });
    return { ok: true, text: '已把鼠标移到 ' + (label(el) || el.tagName.toLowerCase()) + ' 上' };
  }
  function hasText(a) {
    var t = (document.body && document.body.innerText) || '';
    return { ok: true, text: '', found: a.text ? t.indexOf(a.text) >= 0 : false, gone: a.text_gone ? t.indexOf(a.text_gone) < 0 : false };
  }
  function rect(a) {
    var el = needEl(a.ref);
    prep(el);
    var r = topRect(el);
    return { ok: true, text: '', rect: r, viewport: { width: innerWidth, height: innerHeight, dpr: devicePixelRatio || 1 } };
  }
  function point(a) {
    var el = document.elementFromPoint(a.x, a.y);
    if (!el) return { ok: false, text: '坐标处没有元素' };
    return { ok: true, text: describe(el, roleOf(el) === 'generic' ? 'element' : roleOf(el), ''), ref: refFor(el) };
  }
  function consoleLogs(a) {
    var list = a.only_errors ? logs.filter(function (l) {
      return l.level === 'error' || l.level === 'warn';
    }) : logs;
    if (!list.length) return { ok: true, text: a.only_errors ? '没有错误或警告' : '控制台没有输出' };
    return { ok: true, text: list.slice(-100).map(function (l) {
      return '[' + l.level + '] ' + l.text;
    }).join('\n') };
  }
  /** 等页面稳定：0.5 秒没有 DOM 变化、文档加载完，最多 max 毫秒 */
  function settle(a) {
    var max = Math.min(Number(a.max) || 3000, 15000);
    return new Promise(function (resolve) {
      var last = Date.now();
      var start = last;
      var mo = new MutationObserver(function () {
        last = Date.now();
      });
      try {
        mo.observe(document.documentElement, { childList: true, subtree: true, attributes: true, characterData: true });
      } catch (e) {}
      (function tick() {
        var now = Date.now();
        if ((now - last > 500 && document.readyState === 'complete') || now - start > max) {
          mo.disconnect();
          resolve({ ok: true, text: '', waited: now - start });
        } else setTimeout(tick, 100);
      })();
    });
  }
  function state() {
    return { ok: true, text: header(), title: document.title, url: location.href, ready: document.readyState, scroll_y: scrollY, height: document.documentElement.scrollHeight, viewport: { width: innerWidth, height: innerHeight, dpr: devicePixelRatio || 1 } };
  }
  function evaluate(a) {
    var body = String(a.script || '');
    if (!body.trim()) throw new Error('缺少 script');
    if (!/\breturn\b/.test(body)) body = 'return (' + body + ');';
    var fn = new Function(body); // eslint-disable-line no-new-func
    return Promise.resolve(fn.call(window)).then(function (v) {
      var s;
      try {
        s = typeof v === 'string' ? v : JSON.stringify(v, null, 1);
      } catch (e) {
        s = String(v);
      }
      if (s === undefined) s = 'undefined';
      return { ok: true, text: s.length > 10000 ? s.slice(0, 10000) + '…（已截断）' : s };
    });
  }

  /** 用户填写的登录信息（只由原生端在用户提交填写卡片后调用，docs/worker-browser.md）：不回显内容 */
  function secret(a) {
    var el = needEl(a.ref);
    typeInto(el, String(a.value == null ? '' : a.value), true, true);
    return { ok: true, text: '已填写 ' + label(el) };
  }

  var CMDS = { snapshot: snapshot, secret: secret, find: find, text: text, click: click, type: type, fill: fill, select: select, press: press, scroll: scroll, hover: hover, has_text: hasText, rect: rect, point: point, console: consoleLogs, settle: settle, state: state, evaluate: evaluate,
    highlight: function (a) {
      if (a.ref) highlight(topRect(needEl(a.ref)));
      else highlight({ left: a.x, top: a.y, width: 0, height: 0 }, true);
      return { ok: true, text: '' };
    }
  };

  function exec(json) {
    var req;
    try {
      req = typeof json === 'string' ? JSON.parse(json) : json;
    } catch (e) {
      return Promise.resolve(JSON.stringify({ ok: false, text: '命令格式不对' }));
    }
    var f = CMDS[req.cmd];
    if (!f) return Promise.resolve(JSON.stringify({ ok: false, text: '不支持的命令 ' + req.cmd }));
    return Promise.resolve()
      .then(function () {
        return f(req.args || {});
      })
      .then(
        function (r) {
          return JSON.stringify(r);
        },
        function (e) {
          return JSON.stringify({ ok: false, text: (e && e.message) || String(e) });
        }
      );
  }

  /** 把结果送回原生端（不能直接拿 Promise 结果的平台） */
  function deliver(id, result) {
    try {
      if (window.LimonBridge && typeof window.LimonBridge.result === 'function') return window.LimonBridge.result(String(id), result); // 安卓 / 鸿蒙
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.limonAgent) return window.webkit.messageHandlers.limonAgent.postMessage({ id: String(id), result: result }); // Apple / WebKitGTK
      if (window.chrome && window.chrome.webview) return window.chrome.webview.postMessage({ limonAgent: true, id: String(id), result: result }); // WebView2
    } catch (e) {}
    results[id] = result;
  }
  var results = {};

  var api = {
    version: VERSION,
    exec: exec,
    run: function (json, id) {
      exec(json).then(function (r) {
        deliver(id, r);
      });
      return true;
    },
    /** 轮询取结果（deliver 不可用时） */
    take: function (id) {
      var r = results[id];
      delete results[id];
      return r === undefined ? null : r;
    }
  };
  try {
    Object.defineProperty(window, '__limonAgent', { value: Object.freeze(api), writable: false, configurable: false, enumerable: false });
  } catch (e) {
    window.__limonAgent = api;
  }
})();
