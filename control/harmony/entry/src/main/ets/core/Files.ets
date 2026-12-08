import { common } from '@kit.AbilityKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { cameraPicker } from '@kit.CameraKit';
import { picker, fileIo, fileUri } from '@kit.CoreFileKit';
import { pasteboard } from '@kit.BasicServicesKit';

/** 选附件、读写文件、剪贴板（系统选择器，不需要存储与相机权限）。 */

export async function pickPhotos(max: number): Promise<string[]> {
  const opts = new photoAccessHelper.PhotoSelectOptions();
  opts.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
  opts.maxSelectNumber = max;
  const r = await new photoAccessHelper.PhotoViewPicker().select(opts);
  return r.photoUris;
}

export async function takePhoto(context: common.Context): Promise<string> {
  const profile: cameraPicker.PickerProfile = { cameraPosition: 1 };
  const r = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], profile);
  return r.resultCode === 0 ? r.resultUri : '';
}

export async function pickFiles(context: common.Context, max: number): Promise<string[]> {
  const opts = new picker.DocumentSelectOptions();
  opts.maxSelectNumber = max;
  return await new picker.DocumentViewPicker(context).select(opts);
}

/** 读整个文件（附件上限 10 MB，超过的调用方先拒绝）。 */
export function readUri(uri: string): Uint8Array {
  const f = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const size = fileIo.statSync(f.fd).size;
    const buf = new ArrayBuffer(size);
    let off = 0;
    while (off < size) {
      const n = fileIo.readSync(f.fd, buf, { offset: off, length: size - off });
      if (n <= 0) {
        break;
      }
      off += n;
    }
    return new Uint8Array(buf, 0, off);
  } finally {
    fileIo.closeSync(f);
  }
}

export function uriSize(uri: string): number {
  const f = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  try {
    return fileIo.statSync(f.fd).size;
  } finally {
    fileIo.closeSync(f);
  }
}

/** 让用户选保存位置并写入，返回是否保存了。 */
export async function saveBytes(context: common.Context, name: string, data: Uint8Array): Promise<boolean> {
  const opts = new picker.DocumentSaveOptions();
  opts.newFileNames = [name];
  const uris = await new picker.DocumentViewPicker(context).save(opts);
  if (uris.length === 0) {
    return false;
  }
  const f = fileIo.openSync(uris[0], fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try {
    const ab = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
    fileIo.writeSync(f.fd, ab);
  } finally {
    fileIo.closeSync(f);
  }
  return true;
}

/**
 * 把图片存进相册：系统弹框让用户确认（showAssetsCreationDialog，不需要申请受限权限）。
 * 返回 true 已保存、false 用户取消；接口不可用或出错时抛出，调用方改走保存对话框。
 */
export async function saveImageToAlbum(context: common.UIAbilityContext, name: string, mime: string, data: Uint8Array): Promise<boolean> {
  const dot = name.lastIndexOf('.');
  const base = dot > 0 ? name.substring(0, dot) : (name.length > 0 ? name : 'image');
  let ext = dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
  if (ext.length === 0) {
    ext = mime === 'image/jpeg' ? 'jpg' : (mime.startsWith('image/') ? mime.substring(6) : 'png');
  }
  const path = context.cacheDir + '/save-' + Date.now().toString() + '.' + ext;
  const tmp = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try {
    fileIo.writeSync(tmp.fd, data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength));
  } finally {
    fileIo.closeSync(tmp);
  }
  try {
    const helper = photoAccessHelper.getPhotoAccessHelper(context);
    const cfg: photoAccessHelper.PhotoCreationConfig = {
      title: base,
      fileNameExtension: ext,
      photoType: photoAccessHelper.PhotoType.IMAGE
    };
    const dest = await helper.showAssetsCreationDialog([fileUri.getUriFromPath(path)], [cfg]);
    if (dest.length === 0) {
      return false;
    }
    const src = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    const dst = fileIo.openSync(dest[0], fileIo.OpenMode.WRITE_ONLY);
    try {
      fileIo.copyFileSync(src.fd, dst.fd);
    } finally {
      fileIo.closeSync(src);
      fileIo.closeSync(dst);
    }
    return true;
  } finally {
    try {
      fileIo.unlinkSync(path);
    } catch (e) {
      // 临时文件删不掉不影响
    }
  }
}

export function fileNameOf(uri: string): string {
  const clean = uri.split('?')[0];
  const i = clean.lastIndexOf('/');
  const raw = i >= 0 ? clean.substring(i + 1) : clean;
  try {
    return decodeURIComponent(raw);
  } catch (e) {
    return raw;
  }
}

export function mimeOf(name: string): string {
  const i = name.lastIndexOf('.');
  const ext = i >= 0 ? name.substring(i + 1).toLowerCase() : '';
  switch (ext) {
    case 'jpg':
    case 'jpeg': return 'image/jpeg';
    case 'png': return 'image/png';
    case 'gif': return 'image/gif';
    case 'webp': return 'image/webp';
    case 'heic': return 'image/heic';
    case 'bmp': return 'image/bmp';
    case 'pdf': return 'application/pdf';
    case 'txt':
    case 'log':
    case 'md': return 'text/plain';
    case 'json': return 'application/json';
    case 'csv': return 'text/csv';
    case 'zip': return 'application/zip';
    default: return 'application/octet-stream';
  }
}

export function copyText(text: string): void {
  const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
  pasteboard.getSystemPasteboard().setDataSync(data);
}

/** 用系统浏览器打开 http / https 链接。 */
export function openLink(context: common.UIAbilityContext, url: string): void {
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    return;
  }
  context.openLink(url).catch(() => {
    context.startAbility({ action: 'ohos.want.action.viewData', entities: ['entity.system.browsable'], uri: url });
  });
}

/** 把字节转成 data: URL（给渲染器显示图片）。 */
export function dataUrl(mime: string, b64: string): string {
  return 'data:' + (mime.length > 0 ? mime : 'image/png') + ';base64,' + b64;
}
