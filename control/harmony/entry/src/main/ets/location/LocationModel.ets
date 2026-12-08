import { geoLocationManager } from '@kit.LocationKit';
import { abilityAccessCtrl, common, PermissionRequestResult, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { app, BrowserHook } from '../model/AppModel';
import { prefs } from '../model/Prefs';
import { enc } from '../core/Api';

/**
 * 定位（docs/location.md）：执行服务器发来的 location_call，用系统定位拿到位置、系统反地理编码查城市后回报。
 * 只申请「使用 App 期间」的定位权限；App 在后台时不定位。
 */

const PERM_APPROX: Permissions = 'ohos.permission.APPROXIMATELY_LOCATION';
const PERM_PRECISE: Permissions = 'ohos.permission.LOCATION';
/** 自己的定位等待 */
const LOCATE_MS: number = 20000;
/** 城市级可以用的系统缓存位置 */
const CACHE_MS: number = 2 * 60 * 1000;
/** 反查最多等 */
const GEOCODE_MS: number = 5000;

interface LocationMsg {
  type: string;
  call_id?: string;
  session_id?: string;
  precision?: string;
  timeout_ms?: number;
}

class EnabledBody {
  enabled: boolean;

  constructor(v: boolean) {
    this.enabled = v;
  }
}

/** 成功回报 */
class LocationOk {
  ok: boolean = true;
  latitude: number = 0;
  longitude: number = 0;
  accuracy_m: number = 0;
  coord_system: string = 'WGS-84';
  timestamp: number = 0;
  country: string = '';
  province: string = '';
  city: string = '';
  district: string = '';
  address: string = '';
}

/** 失败回报 */
class LocationFail {
  ok: boolean = false;
  code: string;
  error: string;

  constructor(code: string, error: string) {
    this.code = code;
    this.error = error;
  }
}

type LocationResult = LocationOk | LocationFail;

/** 流程里提前结束：带上要回报的失败 */
class Stop extends Error {
  fail: LocationFail;

  constructor(code: string, error: string) {
    super(error);
    this.fail = new LocationFail(code, error);
  }
}

class CallCtx {
  id: string;
  precise: boolean;
  timeoutMs: number;
  canceled: boolean = false;
  onCancel: (() => void)[] = [];

  constructor(m: LocationMsg) {
    this.id = m.call_id ?? '';
    this.precise = m.precision === 'precise';
    this.timeoutMs = m.timeout_ms ?? 90000;
  }

  cancel(): void {
    if (this.canceled) {
      return;
    }
    this.canceled = true;
    const list = this.onCancel;
    this.onCancel = [];
    for (const f of list) {
      f();
    }
  }
}

@ObservedV2
export class LocationModel {
  @Trace enabled: boolean = true;
  private loaded: boolean = false;
  private calls: Map<string, CallCtx> = new Map<string, CallCtx>();

  loadPrefs(): void {
    if (this.loaded) {
      return;
    }
    this.loaded = true;
    this.enabled = prefs.locationEnabled;
  }

  async setEnabled(v: boolean): Promise<void> {
    this.loadPrefs();
    this.enabled = v;
    prefs.setLocationEnabled(v);
    await this.report();
  }

  /** PUT /api/me/location：登录后、每次连上事件流、改开关时 */
  async report(): Promise<void> {
    this.loadPrefs();
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      await api.put<Object>('/api/me/location', new EnabledBody(this.enabled));
    } catch (e) {
      // 老服务器没有这个接口：忽略
    }
  }

  signedOut(): void {
    this.calls.forEach((c: CallCtx) => {
      c.cancel();
    });
    this.calls.clear();
  }

  onMessage(type: string, json: string): void {
    let m: LocationMsg;
    try {
      m = JSON.parse(json) as LocationMsg;
    } catch (e) {
      return;
    }
    const id = m.call_id ?? '';
    if (id.length === 0) {
      return;
    }
    if (type === 'location_cancel') {
      const c = this.calls.get(id);
      if (c !== undefined) {
        c.cancel();
      }
      return;
    }
    const ctx = new CallCtx(m);
    this.calls.set(id, ctx);
    this.runCall(ctx).catch(() => {});
  }

  private async runCall(ctx: CallCtx): Promise<void> {
    this.loadPrefs();
    let r: LocationResult;
    if (!this.enabled) {
      r = new LocationFail('off', '用户关闭了「允许 AI 获取位置」');
    } else if (!app.foreground) {
      r = new LocationFail('background', '设备上的 Limon 在后台，请打开 App');
    } else {
      r = await this.runWithTimeout(ctx);
    }
    this.calls.delete(ctx.id);
    if (ctx.canceled) {
      return;
    }
    await this.post(ctx.id, r);
  }

  /** 整步（含等用户点授权框）不超过服务器给的时限，留 2 秒上传结果。 */
  private runWithTimeout(ctx: CallCtx): Promise<LocationResult> {
    return new Promise<LocationResult>((resolve) => {
      let done = false;
      const finish = (r: LocationResult): void => {
        if (!done) {
          done = true;
          clearTimeout(timer);
          resolve(r);
        }
      };
      const timer = setTimeout(() => {
        finish(new LocationFail('timeout', '定位超时（可能在室内或信号不好）'));
      }, Math.max(ctx.timeoutMs - 2000, 5000));
      ctx.onCancel.push((): void => {
        finish(new LocationFail('unavailable', '已停止'));
      });
      this.locate(ctx).then((res: LocationResult): void => {
        finish(res);
      }).catch((e: Object) => {
        if (e instanceof Stop) {
          finish((e as Stop).fail);
        } else {
          finish(new LocationFail('unavailable', '暂时定位不到：' + errMsg(e)));
        }
      });
    });
  }

  private async locate(ctx: CallCtx): Promise<LocationResult> {
    const context = app.context;
    if (context === null) {
      throw new Stop('unavailable', '暂时定位不到');
    }
    let on = false;
    try {
      on = geoLocationManager.isLocationEnabled();
    } catch (e) {
      throw new Stop('unavailable', '暂时定位不到：' + errMsg(e as Object));
    }
    if (!on) {
      throw new Stop('disabled', '设备的系统定位服务没有打开');
    }
    await ensurePermission(context);
    if (ctx.canceled) {
      throw new Stop('unavailable', '已停止');
    }
    if (!app.foreground) {
      throw new Stop('background', '设备上的 Limon 在后台，请打开 App');
    }
    const loc = await getLocation(ctx.precise);
    const r = new LocationOk();
    r.latitude = loc.latitude;
    r.longitude = loc.longitude;
    r.accuracy_m = Math.round(loc.accuracy);
    r.timestamp = loc.timeStamp > 0 ? loc.timeStamp : Date.now();
    await fillAddress(r);
    return r;
  }

  private async post(id: string, r: LocationResult): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      await api.post<Object>('/api/location/calls/' + enc(id) + '/result', r);
    } catch (e) {
      // 服务器会按超时处理
    }
  }
}

/** 只在还没决定时弹系统授权框；之前拒绝过系统不会再弹，直接回 denied。只给大致位置也照样定位。 */
async function ensurePermission(context: common.UIAbilityContext): Promise<void> {
  const atManager = abilityAccessCtrl.createAtManager();
  const token = context.applicationInfo.accessTokenId;
  try {
    const approx = await atManager.checkAccessToken(token, PERM_APPROX);
    const precise = await atManager.checkAccessToken(token, PERM_PRECISE);
    if (approx === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
      precise === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
      return;
    }
  } catch (e) {
    // 查不到就走申请
  }
  let res: PermissionRequestResult;
  try {
    res = await atManager.requestPermissionsFromUser(context, [PERM_APPROX, PERM_PRECISE]);
  } catch (e) {
    throw new Stop('denied', '用户没有允许 Limon 使用位置（可以在系统设置里打开）');
  }
  for (const v of res.authResults) {
    if (v === 0) {
      return;
    }
  }
  throw new Stop('denied', '用户没有允许 Limon 使用位置（可以在系统设置里打开）');
}

/** city：先看 2 分钟内的系统缓存位置，没有再用快速定位；precise：新的高精度位置。 */
async function getLocation(precise: boolean): Promise<geoLocationManager.Location> {
  if (!precise) {
    try {
      const last = geoLocationManager.getLastLocation();
      if (last.timeStamp > 0 && Date.now() - last.timeStamp < CACHE_MS) {
        return last;
      }
    } catch (e) {
      // 没有缓存位置
    }
  }
  const req: geoLocationManager.SingleLocationRequest = {
    locatingPriority: precise ? geoLocationManager.LocatingPriority.PRIORITY_ACCURACY :
      geoLocationManager.LocatingPriority.PRIORITY_LOCATING_SPEED,
    locatingTimeoutMs: LOCATE_MS
  };
  try {
    return await withTimeout<geoLocationManager.Location>(geoLocationManager.getCurrentLocation(req), LOCATE_MS + 2000);
  } catch (e) {
    if (e instanceof Stop) {
      throw e as Stop;
    }
    const code = (e as BusinessError).code;
    if (code === 201) {
      throw new Stop('denied', '用户没有允许 Limon 使用位置（可以在系统设置里打开）');
    }
    if (code === 3301100) {
      throw new Stop('disabled', '设备的系统定位服务没有打开');
    }
    if (code === 3301200) {
      throw new Stop('timeout', '定位超时（可能在室内或信号不好）');
    }
    throw new Stop('unavailable', '暂时定位不到：' + errMsg(e as Object));
  }
}

/** 系统反地理编码，最多等 5 秒；失败只回经纬度。 */
async function fillAddress(r: LocationOk): Promise<void> {
  try {
    if (!geoLocationManager.isGeocoderAvailable()) {
      return;
    }
    const req: geoLocationManager.ReverseGeoCodeRequest = {
      latitude: r.latitude,
      longitude: r.longitude,
      maxItems: 1,
      locale: 'zh'
    };
    const list = await withTimeout<Array<geoLocationManager.GeoAddress>>(
      geoLocationManager.getAddressesFromLocation(req), GEOCODE_MS);
    if (list.length === 0) {
      return;
    }
    const a = list[0];
    r.country = a.countryName ?? '';
    r.province = a.administrativeArea ?? '';
    r.city = a.locality ?? '';
    r.district = a.subLocality ?? '';
    r.address = a.placeName ?? '';
  } catch (e) {
    // 反查失败不影响结果
  }
}

function withTimeout<T>(p: Promise<T>, ms: number): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => {
      reject(new Stop('timeout', '定位超时（可能在室内或信号不好）'));
    }, ms);
    p.then((v: T) => {
      clearTimeout(timer);
      resolve(v);
    }).catch((e: Object) => {
      clearTimeout(timer);
      reject(e);
    });
  });
}

function errMsg(e: Object): string {
  const m = (e as Error)?.message;
  return m !== undefined && m.length > 0 ? m : String(e);
}

export const locator: LocationModel = new LocationModel();

const hook: BrowserHook = {
  onMessage: (type: string, json: string) => locator.onMessage(type, json),
  onConnected: () => {
    locator.report();
  },
  onSignedOut: () => locator.signedOut()
};
app.locationHook = hook;
