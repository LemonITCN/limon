// Limon 内置浏览器的 Linux WebView（docs/browser.md）。
//
// Flutter 的 Linux 端没有平台视图，这里把 WebKitWebView（webkit2gtk-4.1，GTK 3）当作 GtkOverlay 的叠加子控件，
// 直接盖在 Flutter 视图上：runner（linux/runner/my_application.cc）把 FlView 放进一个 GtkOverlay，
// Dart 侧按页面里占位区域的位置调 frame，每个 WebView 的位置与大小由 get-child-position 给出；
// 没有占位在显示时停在窗口左边外面（大小不变，照常渲染、执行脚本、截图）。
//
// 通道 limon_webview_linux：
//   Dart → 原生：init、create、destroy、frame、load、back、forward、reload、stop、history、evaluate、call、
//               snapshot、dialog、clearData、aiDriving
//   原生 → Dart：event {type, id, ...}（state、started、finished、failed、decide（要回 bool）、scheme、window、
//               close、dialog、crashed、download、fileChooser、external）

#include "include/limon_webview_linux/limon_webview_linux_plugin.h"

#include <cairo.h>
#include <gtk/gtk.h>
#include <webkit2/webkit2.h>

#include <cstring>
#include <map>
#include <string>

namespace {

struct View {
  int64_t id = 0;
  // 弱引用：被 GTK 销毁时自动置空
  WebKitWebView* web = nullptr;
  GdkRectangle rect = {-20000, 0, 1024, 768};
  // HTML 预览：独立的临时配置，不参与 AI 操作
  bool preview = false;
};

struct Plugin {
  FlMethodChannel* channel = nullptr;
  GtkWidget* fl_view = nullptr;
  GtkOverlay* overlay = nullptr;
  WebKitWebContext* context = nullptr;
  WebKitWebContext* preview_context = nullptr;
  WebKitUserContentManager* ucm = nullptr;
  WebKitSettings* settings = nullptr;
  WebKitSettings* preview_settings = nullptr;
  std::map<int64_t, View*> views;
  std::map<int64_t, WebKitScriptDialog*> dialogs;
  int64_t next_id = 1;
  int64_t next_dialog = 1;
  bool ai_driving = false;
};

Plugin* g = nullptr;

const char kIdKey[] = "limon-webview-id";

int64_t id_of(gpointer web) {
  return GPOINTER_TO_INT(g_object_get_data(G_OBJECT(web), kIdKey));
}

View* view_of(gpointer web) {
  if (web == nullptr) return nullptr;
  auto it = g->views.find(id_of(web));
  return it == g->views.end() ? nullptr : it->second;
}

View* view_by_id(int64_t id) {
  auto it = g->views.find(id);
  if (it == g->views.end() || it->second->web == nullptr) return nullptr;
  return it->second;
}

std::string scheme_of(const char* uri) {
  if (uri == nullptr) return "";
  const char* c = strchr(uri, ':');
  if (c == nullptr) return "";
  std::string s(uri, c - uri);
  for (auto& ch : s) ch = g_ascii_tolower(ch);
  return s;
}

bool is_http(const std::string& s) { return s == "http" || s == "https"; }
bool frame_scheme_ok(const std::string& s) { return is_http(s) || s == "about" || s == "data" || s == "blob"; }

// ---------------- 原生 → Dart ----------------

FlValue* new_event(const char* type, int64_t id) {
  FlValue* m = fl_value_new_map();
  fl_value_set_string_take(m, "type", fl_value_new_string(type));
  fl_value_set_string_take(m, "id", fl_value_new_int(id));
  return m;
}

void set_str(FlValue* m, const char* k, const char* v) { fl_value_set_string_take(m, k, fl_value_new_string(v != nullptr ? v : "")); }

void send(FlValue* args) {
  fl_method_channel_invoke_method(g->channel, "event", args, nullptr, nullptr, nullptr);
  fl_value_unref(args);
}

void put_state(FlValue* m, WebKitWebView* w) {
  set_str(m, "url", webkit_web_view_get_uri(w));
  set_str(m, "title", webkit_web_view_get_title(w));
  fl_value_set_string_take(m, "canBack", fl_value_new_bool(webkit_web_view_can_go_back(w)));
  fl_value_set_string_take(m, "canForward", fl_value_new_bool(webkit_web_view_can_go_forward(w)));
  fl_value_set_string_take(m, "progress", fl_value_new_float(webkit_web_view_get_estimated_load_progress(w)));
  fl_value_set_string_take(m, "loading", fl_value_new_bool(webkit_web_view_is_loading(w)));
}

void send_state(WebKitWebView* w, const char* type) {
  View* v = view_of(w);
  if (v == nullptr) return;
  FlValue* m = new_event(type, v->id);
  put_state(m, w);
  send(m);
}

// ---------------- WebView 信号 ----------------

void on_notify(WebKitWebView* w, GParamSpec*, gpointer) { send_state(w, "state"); }

void on_load_changed(WebKitWebView* w, WebKitLoadEvent ev, gpointer) {
  switch (ev) {
    case WEBKIT_LOAD_STARTED:
      send_state(w, "started");
      break;
    case WEBKIT_LOAD_FINISHED:
      send_state(w, "finished");
      break;
    default:
      send_state(w, "state");
  }
}

gboolean on_load_failed(WebKitWebView* w, WebKitLoadEvent, gchar* uri, GError* error, gpointer) {
  View* v = view_of(w);
  if (v == nullptr) return FALSE;
  FlValue* m = new_event("failed", v->id);
  set_str(m, "failingUrl", uri);
  set_str(m, "message", error != nullptr ? error->message : "");
  put_state(m, w);
  send(m);
  return FALSE;
}

void on_crashed(WebKitWebView* w, WebKitWebProcessTerminationReason, gpointer) {
  View* v = view_of(w);
  if (v != nullptr) send(new_event("crashed", v->id));
}

void on_close(WebKitWebView* w, gpointer) {
  View* v = view_of(w);
  if (v != nullptr) send(new_event("close", v->id));
}

gboolean on_permission(WebKitWebView*, WebKitPermissionRequest* r, gpointer) {
  // 定位、通知、摄像头等一律拒绝
  webkit_permission_request_deny(r);
  return TRUE;
}

gboolean on_file_chooser(WebKitWebView* w, WebKitFileChooserRequest* r, gpointer) {
  View* v = view_of(w);
  if (v == nullptr || v->preview || !g->ai_driving) return FALSE;
  // 模型不能上传文件：取消，Dart 侧记一条说明
  webkit_file_chooser_request_cancel(r);
  send(new_event("fileChooser", v->id));
  return TRUE;
}

gboolean on_script_dialog(WebKitWebView* w, WebKitScriptDialog* d, gpointer) {
  View* v = view_of(w);
  if (v == nullptr) return FALSE;
  WebKitScriptDialogType t = webkit_script_dialog_get_dialog_type(d);
  if (t == WEBKIT_SCRIPT_DIALOG_BEFORE_UNLOAD_CONFIRM) {
    webkit_script_dialog_confirm_set_confirmed(d, TRUE);
    return TRUE;
  }
  // 预览页用 WebKit 自带的对话框
  if (v->preview) return FALSE;
  // 挂起：Dart 在面板顶部显示，模型用 dialog 工具或用户直接点，回 dialog 方法
  int64_t did = g->next_dialog++;
  g->dialogs[did] = webkit_script_dialog_ref(d);
  FlValue* m = new_event("dialog", v->id);
  fl_value_set_string_take(m, "dialogId", fl_value_new_int(did));
  set_str(m, "kind", t == WEBKIT_SCRIPT_DIALOG_CONFIRM ? "confirm" : (t == WEBKIT_SCRIPT_DIALOG_PROMPT ? "prompt" : "alert"));
  set_str(m, "message", webkit_script_dialog_get_message(d));
  set_str(m, "defaultValue", t == WEBKIT_SCRIPT_DIALOG_PROMPT ? webkit_script_dialog_prompt_get_default_text(d) : "");
  send(m);
  return TRUE;
}

void decide_done(GObject* src, GAsyncResult* res, gpointer data) {
  WebKitPolicyDecision* d = WEBKIT_POLICY_DECISION(data);
  g_autoptr(GError) error = nullptr;
  g_autoptr(FlMethodResponse) r = fl_method_channel_invoke_method_finish(FL_METHOD_CHANNEL(src), res, &error);
  bool allow = true;
  if (r != nullptr && FL_IS_METHOD_SUCCESS_RESPONSE(r)) {
    FlValue* v = fl_method_success_response_get_result(FL_METHOD_SUCCESS_RESPONSE(r));
    if (v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_BOOL) allow = fl_value_get_bool(v);
  }
  if (allow) {
    webkit_policy_decision_use(d);
  } else {
    webkit_policy_decision_ignore(d);
  }
  g_object_unref(d);
}

gboolean on_decide_policy(WebKitWebView* w, WebKitPolicyDecision* d, WebKitPolicyDecisionType type, gpointer) {
  View* v = view_of(w);
  if (v == nullptr) return FALSE;
  if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION || type == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION) {
    WebKitNavigationAction* a = webkit_navigation_policy_decision_get_navigation_action(WEBKIT_NAVIGATION_POLICY_DECISION(d));
    WebKitURIRequest* req = webkit_navigation_action_get_request(a);
    const char* uri = webkit_uri_request_get_uri(req);
    std::string s = scheme_of(uri);
    if (v->preview) {
      // 预览页：点到的 http / https 链接、提交的表单、新窗口交给系统浏览器；页面自己加载的子框架照常
      WebKitNavigationType nt = webkit_navigation_action_get_navigation_type(a);
      if (is_http(s) && (type == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION || nt == WEBKIT_NAVIGATION_TYPE_LINK_CLICKED ||
                         nt == WEBKIT_NAVIGATION_TYPE_FORM_SUBMITTED)) {
        webkit_policy_decision_ignore(d);
        FlValue* m = new_event("external", v->id);
        set_str(m, "url", uri);
        send(m);
        return TRUE;
      }
      if (!frame_scheme_ok(s)) {
        webkit_policy_decision_ignore(d);
        return TRUE;
      }
      return FALSE;
    }
    // 协议白名单（file、javascript、自定义协议、intent:// 一律拒绝）
    if (uri != nullptr && *uri != '\0' && !frame_scheme_ok(s)) {
      webkit_policy_decision_ignore(d);
      FlValue* m = new_event("scheme", v->id);
      set_str(m, "url", uri);
      send(m);
      return TRUE;
    }
    return FALSE;
  }
  if (type == WEBKIT_POLICY_DECISION_TYPE_RESPONSE) {
    WebKitResponsePolicyDecision* rd = WEBKIT_RESPONSE_POLICY_DECISION(d);
    // 只管主框架的主文档；WebKitGTK 的导航决定分不出是不是主框架，逐站授权在这里做
    if (v->preview || !g->ai_driving || !webkit_response_policy_decision_is_main_frame_main_resource(rd)) return FALSE;
    // 不能显示的类型走下载（download-started 里处理）
    if (!webkit_response_policy_decision_is_mime_type_supported(rd)) return FALSE;
    WebKitURIRequest* req = webkit_response_policy_decision_get_request(rd);
    const char* uri = webkit_uri_request_get_uri(req);
    if (!is_http(scheme_of(uri))) return FALSE;
    const char* method = webkit_uri_request_get_http_method(req);
    FlValue* m = new_event("decide", v->id);
    set_str(m, "url", uri);
    fl_value_set_string_take(m, "post", fl_value_new_bool(method != nullptr && g_ascii_strcasecmp(method, "POST") == 0));
    fl_method_channel_invoke_method(g->channel, "event", m, nullptr, decide_done, g_object_ref(d));
    fl_value_unref(m);
    return TRUE;
  }
  return FALSE;
}

View* add_view(WebKitWebView* web, bool preview);

GtkWidget* on_create(WebKitWebView* w, WebKitNavigationAction*, gpointer) {
  View* parent = view_of(w);
  if (parent == nullptr || parent->preview) return nullptr;
  // 新窗口（target=_blank、window.open）：建一个关联的 WebView，Dart 侧开成新标签页（满了就销毁）
  auto* nw = WEBKIT_WEB_VIEW(g_object_new(WEBKIT_TYPE_WEB_VIEW, "related-view", w, "user-content-manager", g->ucm, "settings",
                                          g->settings, nullptr));
  View* v = add_view(nw, false);
  FlValue* m = new_event("window", parent->id);
  fl_value_set_string_take(m, "child", fl_value_new_int(v->id));
  send(m);
  return GTK_WIDGET(nw);
}

void on_download_started(WebKitWebContext*, WebKitDownload* dl, gpointer) {
  // 内置浏览器里不直接下载：取消，交给 Dart（模型触发的告诉模型；用户点的交给系统浏览器）
  WebKitURIRequest* req = webkit_download_get_request(dl);
  std::string uri = req != nullptr && webkit_uri_request_get_uri(req) != nullptr ? webkit_uri_request_get_uri(req) : "";
  WebKitWebView* w = webkit_download_get_web_view(dl);
  View* v = view_of(w);
  webkit_download_cancel(dl);
  FlValue* m = new_event("download", v != nullptr ? v->id : 0);
  set_str(m, "url", uri.c_str());
  send(m);
}

gboolean on_child_position(GtkOverlay*, GtkWidget* widget, GdkRectangle* alloc, gpointer) {
  View* v = view_of(widget);
  if (v == nullptr) return FALSE;
  GtkRequisition min;
  gtk_widget_get_preferred_size(widget, &min, nullptr);
  *alloc = v->rect;
  return TRUE;
}

/// 点到 Flutter 区域时把键盘焦点拿回 Flutter（点过网页后焦点在 WebView 上）
void on_overlay_pressed(GtkGestureMultiPress* gesture, gint, gdouble, gdouble, gpointer) {
  const GdkEvent* ev = gtk_gesture_get_last_event(GTK_GESTURE(gesture), gtk_gesture_get_last_updated_sequence(GTK_GESTURE(gesture)));
  if (ev == nullptr) return;
  GtkWidget* target = gtk_get_event_widget(const_cast<GdkEvent*>(ev));
  for (GtkWidget* p = target; p != nullptr; p = gtk_widget_get_parent(p)) {
    if (WEBKIT_IS_WEB_VIEW(p)) return;
  }
  if (g->fl_view != nullptr && !gtk_widget_has_focus(g->fl_view)) gtk_widget_grab_focus(g->fl_view);
}

View* add_view(WebKitWebView* web, bool preview) {
  auto* v = new View();
  v->id = g->next_id++;
  v->preview = preview;
  v->web = web;
  g_object_ref_sink(web);
  g_object_add_weak_pointer(G_OBJECT(web), reinterpret_cast<gpointer*>(&v->web));
  g_object_set_data(G_OBJECT(web), kIdKey, GINT_TO_POINTER(v->id));
  g->views[v->id] = v;

  g_signal_connect(web, "notify::title", G_CALLBACK(on_notify), nullptr);
  g_signal_connect(web, "notify::uri", G_CALLBACK(on_notify), nullptr);
  g_signal_connect(web, "notify::estimated-load-progress", G_CALLBACK(on_notify), nullptr);
  g_signal_connect(web, "load-changed", G_CALLBACK(on_load_changed), nullptr);
  g_signal_connect(web, "load-failed", G_CALLBACK(on_load_failed), nullptr);
  g_signal_connect(web, "web-process-terminated", G_CALLBACK(on_crashed), nullptr);
  g_signal_connect(web, "close", G_CALLBACK(on_close), nullptr);
  g_signal_connect(web, "permission-request", G_CALLBACK(on_permission), nullptr);
  g_signal_connect(web, "run-file-chooser", G_CALLBACK(on_file_chooser), nullptr);
  g_signal_connect(web, "script-dialog", G_CALLBACK(on_script_dialog), nullptr);
  g_signal_connect(web, "decide-policy", G_CALLBACK(on_decide_policy), nullptr);
  g_signal_connect(web, "create", G_CALLBACK(on_create), nullptr);

  gtk_overlay_add_overlay(g->overlay, GTK_WIDGET(web));
  gtk_widget_show(GTK_WIDGET(web));
  return v;
}

void destroy_view(int64_t id) {
  auto it = g->views.find(id);
  if (it == g->views.end()) return;
  View* v = it->second;
  g->views.erase(it);
  if (v->web != nullptr) {
    WebKitWebView* w = v->web;
    // 已从表里拿掉：之后的信号回调都找不到它，什么也不做
    webkit_web_view_stop_loading(w);
    // 从 Overlay 拿掉并销毁（WebKit 另外持有的引用也随之失效）；还活着再放掉自己的引用
    gtk_widget_destroy(GTK_WIDGET(w));
    if (v->web != nullptr) {
      g_object_remove_weak_pointer(G_OBJECT(v->web), reinterpret_cast<gpointer*>(&v->web));
      g_object_unref(v->web);
    }
  }
  delete v;
}

// ---------------- Dart → 原生 ----------------

FlValue* arg(FlValue* args, const char* k) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return nullptr;
  return fl_value_lookup_string(args, k);
}

std::string arg_str(FlValue* args, const char* k) {
  FlValue* v = arg(args, k);
  return v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_STRING ? fl_value_get_string(v) : "";
}

int64_t arg_int(FlValue* args, const char* k, int64_t def = 0) {
  FlValue* v = arg(args, k);
  if (v == nullptr) return def;
  if (fl_value_get_type(v) == FL_VALUE_TYPE_INT) return fl_value_get_int(v);
  if (fl_value_get_type(v) == FL_VALUE_TYPE_FLOAT) return static_cast<int64_t>(fl_value_get_float(v));
  return def;
}

double arg_num(FlValue* args, const char* k, double def = 0) {
  FlValue* v = arg(args, k);
  if (v == nullptr) return def;
  if (fl_value_get_type(v) == FL_VALUE_TYPE_FLOAT) return fl_value_get_float(v);
  if (fl_value_get_type(v) == FL_VALUE_TYPE_INT) return static_cast<double>(fl_value_get_int(v));
  return def;
}

bool arg_bool(FlValue* args, const char* k) {
  FlValue* v = arg(args, k);
  return v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_BOOL && fl_value_get_bool(v);
}

void reply(FlMethodCall* call, FlValue* result) {
  fl_method_call_respond_success(call, result, nullptr);
  if (result != nullptr) fl_value_unref(result);
}

void reply_error(FlMethodCall* call, const char* code, const char* message) {
  fl_method_call_respond_error(call, code, message, nullptr, nullptr);
}

FlValue* js_to_value(JSCValue* v) {
  if (v == nullptr || jsc_value_is_undefined(v) || jsc_value_is_null(v)) return fl_value_new_null();
  if (jsc_value_is_string(v)) {
    g_autofree char* s = jsc_value_to_string(v);
    return fl_value_new_string(s != nullptr ? s : "");
  }
  g_autofree char* json = jsc_value_to_json(v, 0);
  if (json != nullptr) return fl_value_new_string(json);
  g_autofree char* s = jsc_value_to_string(v);
  return fl_value_new_string(s != nullptr ? s : "");
}

void evaluate_done(GObject* src, GAsyncResult* res, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  g_autoptr(GError) error = nullptr;
  JSCValue* v = webkit_web_view_evaluate_javascript_finish(WEBKIT_WEB_VIEW(src), res, &error);
  if (v == nullptr) {
    reply_error(call, "js", error != nullptr ? error->message : "脚本执行失败");
    return;
  }
  reply(call, js_to_value(v));
  g_object_unref(v);
}

void call_done(GObject* src, GAsyncResult* res, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  g_autoptr(GError) error = nullptr;
  JSCValue* v = webkit_web_view_call_async_javascript_function_finish(WEBKIT_WEB_VIEW(src), res, &error);
  if (v == nullptr) {
    reply_error(call, "js", error != nullptr ? error->message : "脚本执行失败");
    return;
  }
  reply(call, js_to_value(v));
  g_object_unref(v);
}

cairo_status_t png_write(void* closure, const unsigned char* data, unsigned int length) {
  g_byte_array_append(static_cast<GByteArray*>(closure), data, length);
  return CAIRO_STATUS_SUCCESS;
}

void snapshot_done(GObject* src, GAsyncResult* res, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  g_autoptr(GError) error = nullptr;
  cairo_surface_t* s = webkit_web_view_get_snapshot_finish(WEBKIT_WEB_VIEW(src), res, &error);
  if (s == nullptr) {
    reply_error(call, "snapshot", error != nullptr ? error->message : "截图失败");
    return;
  }
  GByteArray* buf = g_byte_array_new();
  cairo_status_t st = cairo_surface_write_to_png_stream(s, png_write, buf);
  cairo_surface_destroy(s);
  if (st != CAIRO_STATUS_SUCCESS) {
    g_byte_array_unref(buf);
    reply_error(call, "snapshot", "截图编码失败");
    return;
  }
  reply(call, fl_value_new_uint8_list(buf->data, buf->len));
  g_byte_array_unref(buf);
}

void clear_done(GObject* src, GAsyncResult* res, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  g_autoptr(GError) error = nullptr;
  webkit_website_data_manager_clear_finish(WEBKIT_WEBSITE_DATA_MANAGER(src), res, &error);
  reply(call, fl_value_new_bool(error == nullptr));
}

void init_contexts(FlValue* args) {
  if (g->context != nullptr) return;
  std::string data = arg_str(args, "dataDir");
  std::string cache = arg_str(args, "cacheDir");
  std::string script = arg_str(args, "script");
  g_mkdir_with_parents(data.c_str(), 0700);
  g_mkdir_with_parents(cache.c_str(), 0700);

  // 独立、长期保留的配置：与系统浏览器、对话区都不共享
  WebKitWebsiteDataManager* dm = webkit_website_data_manager_new("base-data-directory", data.c_str(), "base-cache-directory",
                                                                  cache.c_str(), nullptr);
  g->context = webkit_web_context_new_with_website_data_manager(dm);
  g_object_unref(dm);
  webkit_web_context_set_cache_model(g->context, WEBKIT_CACHE_MODEL_WEB_BROWSER);
  g_autofree char* cookies = g_build_filename(data.c_str(), "cookies.sqlite", nullptr);
  webkit_cookie_manager_set_persistent_storage(webkit_web_context_get_cookie_manager(g->context), cookies,
                                               WEBKIT_COOKIE_PERSISTENT_STORAGE_SQLITE);
  g_signal_connect(g->context, "download-started", G_CALLBACK(on_download_started), nullptr);

  // 共享注入脚本：所有 frame、document-start
  g->ucm = webkit_user_content_manager_new();
  if (!script.empty()) {
    WebKitUserScript* us = webkit_user_script_new(script.c_str(), WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES,
                                                  WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, nullptr, nullptr);
    webkit_user_content_manager_add_script(g->ucm, us);
    webkit_user_script_unref(us);
  }

  bool devtools = arg_bool(args, "devtools");
  g->settings = webkit_settings_new();
  g_object_set(g->settings, "enable-developer-extras", devtools, "javascript-can-open-windows-automatically", TRUE,
               "media-playback-requires-user-gesture", TRUE, "allow-file-access-from-file-urls", FALSE,
               "allow-universal-access-from-file-urls", FALSE, nullptr);

  // HTML 预览：临时配置（不留 Cookie 与存储）
  g->preview_context = webkit_web_context_new_ephemeral();
  g->preview_settings = webkit_settings_new();
  g_object_set(g->preview_settings, "enable-developer-extras", FALSE, "allow-file-access-from-file-urls", FALSE,
               "allow-universal-access-from-file-urls", FALSE, nullptr);
}

void on_method_call(FlMethodChannel*, FlMethodCall* call, gpointer) {
  const gchar* m = fl_method_call_get_name(call);
  FlValue* a = fl_method_call_get_args(call);

  if (strcmp(m, "init") == 0) {
    if (g->overlay == nullptr) {
      reply_error(call, "unavailable", "Flutter 视图不在 GtkOverlay 里（linux/runner/my_application.cc）");
      return;
    }
    init_contexts(a);
    reply(call, fl_value_new_bool(true));
    return;
  }
  if (strcmp(m, "aiDriving") == 0) {
    g->ai_driving = arg_bool(a, "on");
    reply(call, nullptr);
    return;
  }
  if (strcmp(m, "dialog") == 0) {
    auto it = g->dialogs.find(arg_int(a, "dialogId"));
    if (it != g->dialogs.end()) {
      WebKitScriptDialog* d = it->second;
      g->dialogs.erase(it);
      bool accept = arg_bool(a, "accept");
      switch (webkit_script_dialog_get_dialog_type(d)) {
        case WEBKIT_SCRIPT_DIALOG_CONFIRM:
        case WEBKIT_SCRIPT_DIALOG_BEFORE_UNLOAD_CONFIRM:
          webkit_script_dialog_confirm_set_confirmed(d, accept);
          break;
        case WEBKIT_SCRIPT_DIALOG_PROMPT:
          if (accept) webkit_script_dialog_prompt_set_text(d, arg_str(a, "text").c_str());
          break;
        default:
          break;
      }
      webkit_script_dialog_close(d);
      webkit_script_dialog_unref(d);
    }
    reply(call, nullptr);
    return;
  }
  if (strcmp(m, "clearData") == 0) {
    if (g->context == nullptr) {
      reply(call, fl_value_new_bool(true));
      return;
    }
    WebKitWebsiteDataManager* dm = webkit_web_context_get_website_data_manager(g->context);
    webkit_website_data_manager_clear(dm, WEBKIT_WEBSITE_DATA_ALL, 0, nullptr, clear_done, g_object_ref(call));
    return;
  }
  if (strcmp(m, "create") == 0) {
    if (g->context == nullptr) {
      reply_error(call, "unavailable", "还没有初始化");
      return;
    }
    bool preview = arg_bool(a, "preview");
    WebKitWebView* w;
    if (preview) {
      w = WEBKIT_WEB_VIEW(g_object_new(WEBKIT_TYPE_WEB_VIEW, "web-context", g->preview_context, "settings", g->preview_settings, nullptr));
    } else {
      w = WEBKIT_WEB_VIEW(g_object_new(WEBKIT_TYPE_WEB_VIEW, "web-context", g->context, "user-content-manager", g->ucm, "settings",
                                       g->settings, nullptr));
    }
    View* v = add_view(w, preview);
    if (preview) webkit_web_view_load_html(w, arg_str(a, "html").c_str(), "about:blank");
    reply(call, fl_value_new_int(v->id));
    return;
  }

  int64_t id = arg_int(a, "id", -1);
  if (strcmp(m, "destroy") == 0) {
    destroy_view(id);
    reply(call, nullptr);
    return;
  }
  View* v = view_by_id(id);
  if (v == nullptr) {
    reply_error(call, "gone", "网页已关闭");
    return;
  }
  WebKitWebView* w = v->web;

  if (strcmp(m, "frame") == 0) {
    GdkRectangle r = {static_cast<int>(arg_num(a, "x")), static_cast<int>(arg_num(a, "y")),
                      MAX(1, static_cast<int>(arg_num(a, "w") + 0.5)), MAX(1, static_cast<int>(arg_num(a, "h") + 0.5))};
    if (r.x != v->rect.x || r.y != v->rect.y || r.width != v->rect.width || r.height != v->rect.height) {
      v->rect = r;
      gtk_widget_queue_allocate(GTK_WIDGET(g->overlay));
    }
    reply(call, nullptr);
  } else if (strcmp(m, "load") == 0) {
    webkit_web_view_load_uri(w, arg_str(a, "url").c_str());
    reply(call, nullptr);
  } else if (strcmp(m, "back") == 0) {
    webkit_web_view_go_back(w);
    reply(call, nullptr);
  } else if (strcmp(m, "forward") == 0) {
    webkit_web_view_go_forward(w);
    reply(call, nullptr);
  } else if (strcmp(m, "reload") == 0) {
    webkit_web_view_reload(w);
    reply(call, nullptr);
  } else if (strcmp(m, "stop") == 0) {
    webkit_web_view_stop_loading(w);
    reply(call, nullptr);
  } else if (strcmp(m, "history") == 0) {
    WebKitBackForwardListItem* it =
        webkit_back_forward_list_get_nth_item(webkit_web_view_get_back_forward_list(w), static_cast<gint>(arg_int(a, "delta")));
    const char* u = it != nullptr ? webkit_back_forward_list_item_get_uri(it) : nullptr;
    reply(call, u != nullptr ? fl_value_new_string(u) : fl_value_new_null());
  } else if (strcmp(m, "focus") == 0) {
    gtk_widget_grab_focus(GTK_WIDGET(w));
    reply(call, nullptr);
  } else if (strcmp(m, "evaluate") == 0) {
    std::string src = arg_str(a, "script");
    webkit_web_view_evaluate_javascript(w, src.c_str(), -1, nullptr, nullptr, nullptr, evaluate_done, g_object_ref(call));
  } else if (strcmp(m, "call") == 0) {
    std::string body = arg_str(a, "body");
    GVariantBuilder b;
    g_variant_builder_init(&b, G_VARIANT_TYPE("a{sv}"));
    FlValue* args = arg(a, "args");
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      for (size_t i = 0; i < fl_value_get_length(args); i++) {
        FlValue* k = fl_value_get_map_key(args, i);
        FlValue* val = fl_value_get_map_value(args, i);
        if (fl_value_get_type(k) != FL_VALUE_TYPE_STRING || fl_value_get_type(val) != FL_VALUE_TYPE_STRING) continue;
        g_variant_builder_add(&b, "{sv}", fl_value_get_string(k), g_variant_new_string(fl_value_get_string(val)));
      }
    }
    webkit_web_view_call_async_javascript_function(w, body.c_str(), -1, g_variant_builder_end(&b), nullptr, nullptr, nullptr, call_done,
                                                   g_object_ref(call));
  } else if (strcmp(m, "snapshot") == 0) {
    webkit_web_view_get_snapshot(w, WEBKIT_SNAPSHOT_REGION_VISIBLE, WEBKIT_SNAPSHOT_OPTIONS_NONE, nullptr, snapshot_done,
                                 g_object_ref(call));
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}

}  // namespace

void limon_webview_linux_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  if (g != nullptr) return;
  g = new Plugin();
  FlView* view = fl_plugin_registrar_get_view(registrar);
  if (view != nullptr) {
    g->fl_view = GTK_WIDGET(view);
    GtkWidget* parent = gtk_widget_get_parent(g->fl_view);
    if (parent != nullptr && GTK_IS_OVERLAY(parent)) {
      g->overlay = GTK_OVERLAY(parent);
      g_signal_connect(g->overlay, "get-child-position", G_CALLBACK(on_child_position), nullptr);
      GtkGesture* press = gtk_gesture_multi_press_new(parent);
      gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(press), GTK_PHASE_CAPTURE);
      gtk_gesture_single_set_button(GTK_GESTURE_SINGLE(press), 0);
      g_signal_connect(press, "pressed", G_CALLBACK(on_overlay_pressed), nullptr);
      g_object_set_data_full(G_OBJECT(parent), "limon-webview-press", press, g_object_unref);
    } else {
      g_warning("limon_webview_linux: FlView 不在 GtkOverlay 里，内置浏览器不可用");
    }
  }
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g->channel = fl_method_channel_new(fl_plugin_registrar_get_messenger(registrar), "limon_webview_linux", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(g->channel, on_method_call, nullptr, nullptr);
}
