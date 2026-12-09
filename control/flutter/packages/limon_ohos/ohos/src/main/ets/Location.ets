import { geoLocationManager } from '@kit.LocationKit';
import { abilityAccessCtrl, common, PermissionRequestResult, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { errMsg } from './Secure';

// 定位（docs/location.md，照旧 ArkTS 客户端 location/LocationModel.ets）：只申请「使用 App 期间」的定位权限。
// 精度、取消、超时、回报都在 Dart 侧（lib/platform/location.dart），这里只做一次定位与反查。

const PERM_APPROX: Permissions = 'ohos.permission.APPROXIMATELY_LOCATION';
const PERM_PRECISE: Permissions = 'ohos.permission.LOCATION';
/** 城市级可以用的系统缓存位置 */
const CACHE_MS: number = 2 * 60 * 1000;
/** 反查最多等 */
const GEOCODE_MS: number = 5000;

/** 带失败代码的错误（code 同 docs/location.md 2.3：denied / disabled / timeout / unavailable） */
export class LocateError extends Error {
  code: string;

  constructor(code: string, message: string) {
    super(message);
    this.code = code;
  }
}

const DENIED: string = '用户没有允许 Limon 使用位置（可以在系统设置里打开）';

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
    throw new LocateError('denied', DENIED);
  }
  for (const v of res.authResults) {
    if (v === 0) {
      return;
    }
  }
  throw new LocateError('denied', DENIED);
}

function withTimeout<T>(p: Promise<T>, ms: number): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => {
      reject(new LocateError('timeout', '定位超时（可能在室内或信号不好）'));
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

/** city：先看 2 分钟内的系统缓存位置，没有再用快速定位；precise：新的高精度位置。 */
export async function locate(context: common.UIAbilityContext, precise: boolean, timeoutMs: number): Promise<Map<string, Object>> {
  let on = false;
  try {
    on = geoLocationManager.isLocationEnabled();
  } catch (e) {
    throw new LocateError('unavailable', '暂时定位不到：' + errMsg(e as Object));
  }
  if (!on) {
    throw new LocateError('disabled', '设备的系统定位服务没有打开');
  }
  await ensurePermission(context);
  let loc: geoLocationManager.Location | null = null;
  if (!precise) {
    try {
      const last = geoLocationManager.getLastLocation();
      if (last.timeStamp > 0 && Date.now() - last.timeStamp < CACHE_MS) {
        loc = last;
      }
    } catch (e) {
      // 没有缓存位置
    }
  }
  if (loc === null) {
    const wait = Math.max(timeoutMs, 5000);
    const req: geoLocationManager.SingleLocationRequest = {
      locatingPriority: precise ? geoLocationManager.LocatingPriority.PRIORITY_ACCURACY :
        geoLocationManager.LocatingPriority.PRIORITY_LOCATING_SPEED,
      locatingTimeoutMs: wait
    };
    try {
      loc = await withTimeout<geoLocationManager.Location>(geoLocationManager.getCurrentLocation(req), wait + 2000);
    } catch (e) {
      if (e instanceof LocateError) {
        throw e as LocateError;
      }
      const code = (e as BusinessError).code;
      if (code === 201) {
        throw new LocateError('denied', DENIED);
      }
      if (code === 3301100) {
        throw new LocateError('disabled', '设备的系统定位服务没有打开');
      }
      if (code === 3301200) {
        throw new LocateError('timeout', '定位超时（可能在室内或信号不好）');
      }
      throw new LocateError('unavailable', '暂时定位不到：' + errMsg(e as Object));
    }
  }
  const out = new Map<string, Object>();
  out.set('latitude', loc.latitude);
  out.set('longitude', loc.longitude);
  out.set('accuracy', loc.accuracy);
  out.set('timestamp', loc.timeStamp > 0 ? loc.timeStamp : Date.now());
  return out;
}

/** 系统反地理编码，最多等 5 秒；查不到返回 null。 */
export async function reverseGeocode(latitude: number, longitude: number): Promise<Map<string, Object> | null> {
  try {
    if (!geoLocationManager.isGeocoderAvailable()) {
      return null;
    }
    const req: geoLocationManager.ReverseGeoCodeRequest = {
      latitude: latitude,
      longitude: longitude,
      maxItems: 1,
      locale: 'zh'
    };
    const list = await withTimeout<Array<geoLocationManager.GeoAddress>>(
      geoLocationManager.getAddressesFromLocation(req), GEOCODE_MS);
    if (list.length === 0) {
      return null;
    }
    const a = list[0];
    const out = new Map<string, Object>();
    out.set('country', a.countryName ?? '');
    out.set('province', a.administrativeArea ?? '');
    out.set('city', a.locality ?? '');
    out.set('subAdministrativeArea', a.subAdministrativeArea ?? '');
    out.set('district', a.subLocality ?? '');
    out.set('street', a.roadName ?? '');
    out.set('address', a.placeName ?? '');
    return out;
  } catch (e) {
    // 反查失败不影响结果
    return null;
  }
}
