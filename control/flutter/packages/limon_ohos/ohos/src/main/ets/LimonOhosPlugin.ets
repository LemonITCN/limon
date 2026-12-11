import {
  AbilityAware,
  AbilityPluginBinding,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  NewWantListener,
} from '@ohos/flutter_ohos';
import { AbilityConstant, common, Want } from '@kit.AbilityKit';
import { userAuth } from '@kit.UserAuthenticationKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { BioError, bioState, biometricSign, createBiometricKey, deleteBiometricKey, errMsg, SecureStore } from './Secure';
import { locate, LocateError, reverseGeocode } from './Location';
import {
  packageInfo,
  publishNotification,
  requestNotificationPermission,
  saveToGallery,
  share,
  writeTemp,
} from './System';

const CH_LIMON = 'cn.lemonit.limon/ohos';
const CH_SECURE = 'plugins.it_nomads.com/flutter_secure_storage';
const CH_PACKAGE_INFO = 'dev.fluttercommunity.plus/package_info';
const CH_SHARE = 'dev.fluttercommunity.plus/share';
const CH_GAL = 'gal';
const SESSION_PARAM = 'limon.sessionId';

function str(v: ESObject): string {
  return typeof v === 'string' ? v as string : '';
}

function strList(v: ESObject): string[] {
  const out: string[] = [];
  if (v instanceof Array) {
    const arr = v as Array<Object>;
    for (let i = 0; i < arr.length; i++) {
      const x: Object = arr[i];
      if (typeof x === 'string') {
        out.push(x as string);
      }
    }
  }
  return out;
}

function sessionFromWant(want: Want | undefined): string {
  const v: ESObject = want?.parameters?.[SESSION_PARAM];
  return typeof v === 'string' ? v as string : '';
}

/**
 * Limon 鸿蒙端平台能力：自己的通道 cn.lemonit.limon/ohos（生物识别、定位、通知），
 * 以及 flutter_secure_storage / package_info_plus / share_plus / gal 的默认通道（Dart 侧不用改）。
 */
export default class LimonOhosPlugin implements FlutterPlugin, AbilityAware, NewWantListener {
  private channels: MethodChannel[] = [];
  private limon: MethodChannel | null = null;
  private appContext: common.Context | null = null;
  private ability: AbilityPluginBinding | null = null;
  private store: SecureStore | null = null;
  /** 点通知拉起 App 时的会话（Dart 取走一次） */
  private launchSession: string = '';

  getUniqueClassName(): string {
    return 'LimonOhosPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.appContext = binding.getApplicationContext();
    const m = binding.getBinaryMessenger();
    const add = (name: string, h: (call: MethodCall, result: MethodResult) => void): MethodChannel => {
      const c = new MethodChannel(m, name);
      const handler: MethodCallHandler = { onMethodCall: h };
      c.setMethodCallHandler(handler);
      this.channels.push(c);
      return c;
    };
    this.limon = add(CH_LIMON, (call, result) => this.onLimon(call, result));
    add(CH_SECURE, (call, result) => this.onSecure(call, result));
    add(CH_PACKAGE_INFO, (call, result) => this.onPackageInfo(call, result));
    add(CH_SHARE, (call, result) => this.onShare(call, result));
    add(CH_GAL, (call, result) => this.onGal(call, result));
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    for (const c of this.channels) {
      c.setMethodCallHandler(null);
    }
    this.channels = [];
    this.limon = null;
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.ability = binding;
    binding.addOnNewWantListener(this);
    const sid = sessionFromWant(binding.getAbility().launchWant);
    if (sid.length > 0) {
      this.launchSession = sid;
    }
  }

  onDetachedFromAbility(): void {
    this.ability?.removeOnNewWantListener(this);
    this.ability = null;
  }

  onNewWant(want: Want, launchParams: AbilityConstant.LaunchParam): void {
    const sid = sessionFromWant(want);
    if (sid.length > 0) {
      this.limon?.invokeMethod('openSession', sid);
    }
  }

  private uiContext(): common.UIAbilityContext | null {
    const a = this.ability?.getAbility();
    return a !== undefined && a !== null ? a.context : null;
  }

  private secure(): SecureStore {
    if (this.store === null) {
      this.store = new SecureStore(this.appContext as common.Context);
    }
    return this.store;
  }

  // ---------------- cn.lemonit.limon/ohos ----------------

  private onLimon(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'bioStatus': {
        const m = new Map<string, Object>();
        m.set('face', bioState(userAuth.UserAuthType.FACE));
        m.set('fingerprint', bioState(userAuth.UserAuthType.FINGERPRINT));
        result.success(m);
        return;
      }
      case 'bioCreateKey':
        createBiometricKey(str(call.argument('alias')))
          .then((pub: string) => result.success(pub))
          .catch((e: Object) => this.fail(result, e));
        return;
      case 'bioSign': {
        const data: ESObject = call.argument('data');
        if (!(data instanceof Uint8Array)) {
          result.error('failed', '签名内容不对', null);
          return;
        }
        biometricSign(str(call.argument('alias')), data as Uint8Array, str(call.argument('title')))
          .then((sig: string) => result.success(sig))
          .catch((e: Object) => this.fail(result, e));
        return;
      }
      case 'bioDeleteKey':
        deleteBiometricKey(str(call.argument('alias'))).then(() => result.success(null));
        return;
      case 'locate': {
        const ctx = this.uiContext();
        if (ctx === null) {
          result.error('unavailable', '暂时定位不到', null);
          return;
        }
        const precise: ESObject = call.argument('precise');
        const timeout: ESObject = call.argument('timeoutMs');
        locate(ctx, precise === true, typeof timeout === 'number' ? timeout as number : 20000)
          .then((m: Map<string, Object>) => result.success(m))
          .catch((e: Object) => this.fail(result, e));
        return;
      }
      case 'reverseGeocode': {
        const lat: ESObject = call.argument('latitude');
        const lon: ESObject = call.argument('longitude');
        reverseGeocode(lat as number, lon as number).then((m: Map<string, Object> | null) => result.success(m));
        return;
      }
      case 'scanQr': {
        // 系统扫码界面（ScanKit 默认界面，不需要应用自己申请相机权限）；用户取消时返回 null
        const ctx = this.uiContext();
        if (ctx === null) {
          result.error('unavailable', '暂时打不开扫码', null);
          return;
        }
        const opts: scanBarcode.ScanOptions = { scanTypes: [scanCore.ScanType.QR_CODE], enableMultiMode: false, enableAlbum: true };
        scanBarcode.startScanForResult(ctx, opts)
          .then((r: scanBarcode.ScanResult) => result.success(r.originalValue))
          .catch((e: Object) => {
            // 1000500002：用户取消
            if ((e as BusinessError).code === 1000500002) {
              result.success(null);
            } else {
              this.fail(result, e);
            }
          });
        return;
      }
      case 'takeLaunchSession': {
        const s = this.launchSession;
        this.launchSession = '';
        result.success(s);
        return;
      }
      case 'notifyPermission': {
        const ctx = this.uiContext();
        if (ctx === null) {
          result.success(null);
          return;
        }
        requestNotificationPermission(ctx).then(() => result.success(null)).catch(() => result.success(null));
        return;
      }
      case 'notify': {
        const ctx = this.uiContext();
        if (ctx === null) {
          result.success(null);
          return;
        }
        const id: ESObject = call.argument('id');
        publishNotification(ctx, typeof id === 'number' ? id as number : 1, str(call.argument('title')),
          str(call.argument('body')), str(call.argument('sessionId')))
          .then(() => result.success(null))
          .catch((e: Object) => result.error('failed', errMsg(e), null));
        return;
      }
      default:
        result.notImplemented();
    }
  }

  private fail(result: MethodResult, e: Object): void {
    if (e instanceof BioError) {
      result.error((e as BioError).code, (e as BioError).message, null);
    } else if (e instanceof LocateError) {
      result.error((e as LocateError).code, (e as LocateError).message, null);
    } else {
      result.error(e instanceof Error ? 'failed' : 'unavailable', errMsg(e), null);
    }
  }

  // ---------------- flutter_secure_storage ----------------

  private onSecure(call: MethodCall, result: MethodResult): void {
    const known = ['read', 'write', 'delete', 'containsKey', 'readAll', 'deleteAll'];
    if (known.indexOf(call.method) < 0) {
      result.notImplemented();
      return;
    }
    this.secureCall(call)
      .then((v: Object | null) => result.success(v))
      .catch((e: Object) => result.error('Exception', errMsg(e), null));
  }

  private async secureCall(call: MethodCall): Promise<Object | null> {
    const s = this.secure();
    const key = str(call.argument('key'));
    switch (call.method) {
      case 'read':
        return await s.read(key);
      case 'write':
        await s.write(key, str(call.argument('value')));
        return null;
      case 'delete':
        await s.remove(key);
        return null;
      case 'containsKey':
        return s.contains(key);
      case 'readAll':
        return await s.readAll();
      default:
        await s.clear();
        return null;
    }
  }

  // ---------------- package_info_plus ----------------

  private onPackageInfo(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'getAll') {
      result.notImplemented();
      return;
    }
    try {
      result.success(packageInfo(this.appContext as common.Context));
    } catch (e) {
      result.error('Name not found', errMsg(e as Object), null);
    }
  }

  // ---------------- share_plus ----------------

  private onShare(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'share') {
      result.notImplemented();
      return;
    }
    const ctx = this.uiContext();
    if (ctx === null) {
      result.success('dev.fluttercommunity.plus/share/unavailable');
      return;
    }
    share(ctx, str(call.argument('text')), str(call.argument('uri')), strList(call.argument('paths')),
      strList(call.argument('mimeTypes')))
      .then(() => result.success('dev.fluttercommunity.plus/share/unavailable'))
      .catch((e: Object) => result.error('Share failed', errMsg(e), null));
  }

  // ---------------- gal ----------------

  private onGal(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      // 走系统「保存到图库」确认框，不需要相册权限
      case 'hasPermission':
      case 'requestPermission':
        result.success(true);
        return;
      case 'open':
        result.success(null);
        return;
      case 'putImage':
      case 'putVideo':
      case 'putImageBytes': {
        const ctx = this.uiContext();
        if (ctx === null) {
          result.error('UNEXPECTED', '没有前台窗口', null);
          return;
        }
        let path = str(call.argument('path'));
        if (call.method === 'putImageBytes') {
          const bytes: ESObject = call.argument('bytes');
          if (!(bytes instanceof Uint8Array)) {
            result.error('NOT_SUPPORTED_FORMAT', '图片数据不对', null);
            return;
          }
          try {
            path = writeTemp(ctx, bytes as Uint8Array, str(call.argument('name')));
          } catch (e) {
            result.error('UNEXPECTED', errMsg(e as Object), null);
            return;
          }
        }
        saveToGallery(ctx, path, call.method === 'putVideo')
          .then(() => result.success(null))
          .catch((e: Object) => result.error('PERMISSION_DENIED', errMsg(e), null));
        return;
      }
      default:
        result.notImplemented();
    }
  }
}
