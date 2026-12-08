//! 内置的网页（server/web 打包产物）：根路径是网页聊天，/admin 是管理后台。

use axum::body::Body;
use axum::http::{header, StatusCode, Uri};
use axum::response::{IntoResponse, Response};

#[derive(rust_embed::RustEmbed)]
#[folder = "web/dist"]
struct Assets;

const RENDERER: &str = "renderer.html";
const RENDERER_CSP: &str = "default-src 'none'; img-src 'self' data: blob:; media-src blob:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; font-src data:; frame-src 'self' about:; connect-src 'none'; frame-ancestors 'self'; base-uri 'none'; form-action 'none'";

pub async fn static_handler(uri: Uri) -> Response {
    let path = uri.path().trim_start_matches('/');
    if path.starts_with("api/") {
        return (StatusCode::NOT_FOUND, axum::Json(serde_json::json!({"error": {"code": "not_found", "message": "接口不存在"}}))).into_response();
    }
    let (file, name) = match Assets::get(path) {
        Some(f) if !path.is_empty() => (f, path.to_string()),
        _ => match Assets::get("index.html") {
            Some(f) => (f, "index.html".to_string()),
            None => return (StatusCode::NOT_FOUND, "管理后台没有打包进来（先在 server/web 运行 npm run build）").into_response(),
        },
    };
    let mime = mime_guess::from_path(&name).first_or_octet_stream();
    let cache = if name == "index.html" || name == RENDERER { "no-cache" } else { "public, max-age=31536000, immutable" };
    let mut b = Response::builder().header(header::CONTENT_TYPE, mime.as_ref()).header(header::CACHE_CONTROL, cache);
    if name == RENDERER {
        // 对话渲染器（control/shared/renderer）是单文件页面，脚本内联；只允许被本站的聊天页嵌入，
        // 不能联网（图片由宿主以 data: 传入）。模型生成的 HTML 在它里面的 sandbox 框架里预览，拿不到本站的 Cookie。
        b = b
            .header(header::CONTENT_SECURITY_POLICY, RENDERER_CSP)
            .header(header::X_FRAME_OPTIONS, "SAMEORIGIN");
    }
    b.body(Body::from(file.data.into_owned())).unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}
