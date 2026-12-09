import { bundleManager, common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { errMsg } from './Secure';

// 应用信息、系统分享、存相册、系统通知。

/** package_info_plus 的 getAll */
export function packageInfo(context: common.Context): Map<string, Object> {
  const out = new Map<string, Object>();
  const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
  let label = 'Limon';
  try {
    if (info.appInfo !== undefined && info.appInfo.labelId > 0) {
      label = context.resourceManager.getStringSync(info.appInfo.labelId);
    }
  } catch (e) {
    // 用默认名
  }
  out.set('appName', label);
  out.set('packageName', info.name);
  out.set('version', info.versionName);
  out.set('buildNumber', String(info.versionCode));
  out.set('buildSignature', '');
  out.set('installTime', String(info.installTime));
  out.set('updateTime', String(info.updateTime));
  return out;
}

function utdOf(mime: string, path: string): string {
  try {
    if (mime.length > 0) {
      const t = uniformTypeDescriptor.getUniformDataTypeByMIMEType(mime);
      if (t.length > 0) {
        return t;
      }
    }
  } catch (e) {
    // 认不出的类型按文件走
  }
  try {
    const dot = path.lastIndexOf('.');
    if (dot > 0) {
      const t = uniformTypeDescriptor.getUniformDataTypeByFilenameExtension(path.substring(dot));
      if (t.length > 0) {
        return t;
      }
    }
  } catch (e) {
    // 同上
  }
  return uniformTypeDescriptor.UniformDataType.FILE;
}

/** share_plus 的 share：文字、链接、沙箱里的文件（查看器保存失败时、手机下载附件） */
export async function share(context: common.UIAbilityContext, text: string, uri: string, paths: string[], mimes: string[]): Promise<void> {
  const records: systemShare.SharedRecord[] = [];
  for (let i = 0; i < paths.length; i++) {
    const p = paths[i];
    records.push({ utd: utdOf(i < mimes.length ? mimes[i] : '', p), uri: fileUri.getUriFromPath(p) });
  }
  if (uri.length > 0) {
    records.push({ utd: uniformTypeDescriptor.UniformDataType.HYPERLINK, content: uri });
  }
  if (text.length > 0) {
    records.push({ utd: uniformTypeDescriptor.UniformDataType.PLAIN_TEXT, content: text });
  }
  if (records.length === 0) {
    return;
  }
  const data = new systemShare.SharedData(records[0]);
  for (let i = 1; i < records.length; i++) {
    data.addRecord(records[i]);
  }
  const controller = new systemShare.ShareController(data);
  await controller.show(context, {
    previewMode: systemShare.SharePreviewMode.DETAIL,
    selectionMode: systemShare.SelectionMode.SINGLE
  });
}

/** 存相册：系统「保存到图库」确认框（不需要相册权限），用户同意后把文件内容写进去。 */
export async function saveToGallery(context: common.UIAbilityContext, path: string, video: boolean): Promise<void> {
  const name = path.substring(path.lastIndexOf('/') + 1);
  const dot = name.lastIndexOf('.');
  const title = dot > 0 ? name.substring(0, dot) : name;
  const ext = dot > 0 ? name.substring(dot + 1) : (video ? 'mp4' : 'png');
  const helper = photoAccessHelper.getPhotoAccessHelper(context);
  const cfg: photoAccessHelper.PhotoCreationConfig[] = [{
    title: title.length > 0 ? title : 'limon',
    fileNameExtension: ext,
    photoType: video ? photoAccessHelper.PhotoType.VIDEO : photoAccessHelper.PhotoType.IMAGE,
    subtype: photoAccessHelper.PhotoSubtype.DEFAULT
  }];
  const dest = await helper.showAssetsCreationDialog([fileUri.getUriFromPath(path)], cfg);
  if (dest.length === 0) {
    throw new Error('用户取消了保存');
  }
  const src = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const dst = fileIo.openSync(dest[0], fileIo.OpenMode.WRITE_ONLY);
    try {
      fileIo.copyFileSync(src.fd, dst.fd);
    } finally {
      fileIo.closeSync(dst);
    }
  } finally {
    fileIo.closeSync(src);
  }
}

/** 把图片字节写成缓存目录里的临时文件（gal 的 putImageBytes） */
export function writeTemp(context: common.Context, bytes: Uint8Array, name: string): string {
  const dir = context.cacheDir + '/limon-gal';
  try {
    fileIo.mkdirSync(dir);
  } catch (e) {
    // 已存在
  }
  const ext = sniffExt(bytes);
  const safe = name.replace(new RegExp('[\\\\/:*?"<>|]', 'g'), '_');
  const path = dir + '/' + (safe.length > 0 ? safe : 'limon') + '.' + ext;
  const f = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
  try {
    fileIo.writeSync(f.fd, bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
  } finally {
    fileIo.closeSync(f);
  }
  return path;
}

function sniffExt(d: Uint8Array): string {
  if (d.length >= 4 && d[0] === 0x89 && d[1] === 0x50 && d[2] === 0x4E && d[3] === 0x47) {
    return 'png';
  }
  if (d.length >= 3 && d[0] === 0xFF && d[1] === 0xD8 && d[2] === 0xFF) {
    return 'jpg';
  }
  if (d.length >= 3 && d[0] === 0x47 && d[1] === 0x49 && d[2] === 0x46) {
    return 'gif';
  }
  if (d.length >= 12 && d[0] === 0x52 && d[1] === 0x49 && d[8] === 0x57 && d[9] === 0x45) {
    return 'webp';
  }
  return 'png';
}

// ---------------- 系统通知 ----------------

/** 进主界面、开关开着时要通知权限（系统弹框，拒绝也不影响使用） */
export async function requestNotificationPermission(context: common.UIAbilityContext): Promise<void> {
  const enabled = await notificationManager.isNotificationEnabled();
  if (!enabled) {
    await notificationManager.requestEnableNotification(context);
  }
}

/** 发本地通知；点通知拉起 / 回到 App，带上会话 ID（EntryAbility 的 want 参数 limon.sessionId） */
export async function publishNotification(context: common.UIAbilityContext, id: number, title: string, body: string,
  sessionId: string): Promise<void> {
  const info: wantAgent.WantAgentInfo = {
    wants: [
      {
        bundleName: context.abilityInfo.bundleName,
        abilityName: context.abilityInfo.name,
        parameters: { 'limon.sessionId': sessionId }
      }
    ],
    actionType: wantAgent.OperationType.START_ABILITY,
    requestCode: id,
    actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
  };
  const agent: WantAgent = await wantAgent.getWantAgent(info);
  const req: notificationManager.NotificationRequest = {
    id: id,
    content: {
      notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
      normal: { title: title, text: body.length > 0 ? body : title }
    },
    wantAgent: agent
  };
  await notificationManager.publish(req);
}

export function describe(e: Object): string {
  return errMsg(e);
}
