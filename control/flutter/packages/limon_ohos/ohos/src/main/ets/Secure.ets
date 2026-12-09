import { huks } from '@kit.UniversalKeystoreKit';
import { userAuth } from '@kit.UserAuthenticationKit';
import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

// 安全存储与生物识别密钥（docs/security.md 1、2.3，照旧 ArkTS 客户端 core/Secure.ets）：
// - 安全存储（flutter_secure_storage 的通道）：HUKS 里一把不可导出的 AES-256-GCM 密钥加密后放 Preferences；
// - 生物识别解锁：HUKS 里一把 ECC P-256 签名密钥，访问控制绑定用户认证（指纹 / 人脸），
//   每次签名前先用 UserAuthKit 拿到认证令牌，HUKS 校验通过才签。

const STORE_KEY_ALIAS: string = 'limon_secure_storage_aes';
const AAD: string = 'limon-secure-v1';
const PREFS_NAME: string = 'limon_secure_storage';

function utf8(s: string): Uint8Array {
  return new util.TextEncoder().encodeInto(s);
}

function fromUtf8(b: Uint8Array): string {
  return util.TextDecoder.create('utf-8').decodeToString(b);
}

export function b64(b: Uint8Array): string {
  return new util.Base64Helper().encodeToStringSync(b);
}

export function fromB64(s: string): Uint8Array {
  return new util.Base64Helper().decodeSync(s);
}

function randomBytes(n: number): Uint8Array {
  const r = cryptoFramework.createRandom();
  return r.generateRandomSync(n).data;
}

function aesProps(purpose: huks.HuksKeyPurpose): huks.HuksParam[] {
  const p: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_AES },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_AES_KEY_SIZE_256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: purpose },
    { tag: huks.HuksTag.HUKS_TAG_PADDING, value: huks.HuksKeyPadding.HUKS_PADDING_NONE },
    { tag: huks.HuksTag.HUKS_TAG_BLOCK_MODE, value: huks.HuksCipherMode.HUKS_MODE_GCM }
  ];
  return p;
}

async function ensureStoreKey(): Promise<void> {
  const exists = await huks.hasKeyItem(STORE_KEY_ALIAS, { properties: [] });
  if (exists) {
    return;
  }
  const opts: huks.HuksOptions = {
    properties: aesProps(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT)
  };
  await huks.generateKeyItem(STORE_KEY_ALIAS, opts);
}

/** 加密：返回 base64(nonce 12 字节 + 密文 + 标签 16 字节)。 */
async function seal(plain: string): Promise<string> {
  await ensureStoreKey();
  const nonce = randomBytes(12);
  const props = aesProps(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_ENCRYPT);
  props.push({ tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: utf8(AAD) });
  props.push({ tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce });
  const opts: huks.HuksOptions = { properties: props };
  const h = await huks.initSession(STORE_KEY_ALIAS, opts);
  opts.inData = utf8(plain);
  const r = await huks.finishSession(h.handle, opts);
  const out = r.outData ?? new Uint8Array(0);
  const all = new Uint8Array(nonce.length + out.length);
  all.set(nonce, 0);
  all.set(out, nonce.length);
  return b64(all);
}

async function open(sealed: string): Promise<string> {
  const all = fromB64(sealed);
  if (all.length < 12 + 16) {
    throw new Error('密文太短');
  }
  const nonce = all.slice(0, 12);
  const cipher = all.slice(12, all.length - 16);
  const tag = all.slice(all.length - 16);
  const props = aesProps(huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_DECRYPT);
  props.push({ tag: huks.HuksTag.HUKS_TAG_ASSOCIATED_DATA, value: utf8(AAD) });
  props.push({ tag: huks.HuksTag.HUKS_TAG_NONCE, value: nonce });
  props.push({ tag: huks.HuksTag.HUKS_TAG_AE_TAG, value: tag });
  const opts: huks.HuksOptions = { properties: props };
  const h = await huks.initSession(STORE_KEY_ALIAS, opts);
  opts.inData = cipher;
  const r = await huks.finishSession(h.handle, opts);
  return fromUtf8(r.outData ?? new Uint8Array(0));
}

/** flutter_secure_storage 的存储：值加密后放在独立的 Preferences 文件里 */
export class SecureStore {
  private prefs: preferences.Preferences;

  constructor(context: common.Context) {
    this.prefs = preferences.getPreferencesSync(context, { name: PREFS_NAME });
  }

  async read(key: string): Promise<string | null> {
    const v = this.prefs.getSync(key, '') as string;
    if (v.length === 0) {
      return null;
    }
    try {
      return await open(v);
    } catch (e) {
      // 密钥丢了（例如数据迁移）：当作没有
      return null;
    }
  }

  async write(key: string, value: string): Promise<void> {
    this.prefs.putSync(key, await seal(value));
    await this.prefs.flush();
  }

  async remove(key: string): Promise<void> {
    this.prefs.deleteSync(key);
    await this.prefs.flush();
  }

  contains(key: string): boolean {
    return this.prefs.hasSync(key);
  }

  async readAll(): Promise<Map<string, string>> {
    const out = new Map<string, string>();
    const all = this.prefs.getAllSync() as Record<string, Object>;
    const keys = Object.keys(all);
    for (const k of keys) {
      const v = await this.read(k);
      if (v !== null) {
        out.set(k, v);
      }
    }
    return out;
  }

  async clear(): Promise<void> {
    this.prefs.clearSync();
    await this.prefs.flush();
  }
}

// ---------------- 生物识别 ----------------

/** 一种认证方式的状态：ok / notEnrolled / locked / unsupported */
export function bioState(t: userAuth.UserAuthType): string {
  try {
    userAuth.getAvailableStatus(t, userAuth.AuthTrustLevel.ATL3);
    return 'ok';
  } catch (e) {
    const code = (e as BusinessError).code;
    if (code === userAuth.UserAuthResultCode.NOT_ENROLLED) {
      return 'notEnrolled';
    }
    if (code === userAuth.UserAuthResultCode.LOCKED) {
      return 'locked';
    }
    return 'unsupported';
  }
}

function availableBioTypes(): userAuth.UserAuthType[] {
  const list: userAuth.UserAuthType[] = [];
  if (bioState(userAuth.UserAuthType.FACE) === 'ok') {
    list.push(userAuth.UserAuthType.FACE);
  }
  if (bioState(userAuth.UserAuthType.FINGERPRINT) === 'ok') {
    list.push(userAuth.UserAuthType.FINGERPRINT);
  }
  return list;
}

function signProps(): huks.HuksParam[] {
  const p: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_ECC },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_ECC_KEY_SIZE_256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN },
    { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256 }
  ];
  return p;
}

/** 带代码的错误（code 给 Dart 侧分类：cancel / invalidated / locked / unavailable / failed） */
export class BioError extends Error {
  code: string;

  constructor(code: string, message: string) {
    super(message);
    this.code = code;
  }
}

export async function deleteBiometricKey(alias: string): Promise<void> {
  try {
    const exists = await huks.hasKeyItem(alias, { properties: [] });
    if (exists) {
      await huks.deleteKeyItem(alias, { properties: [] });
    }
  } catch (e) {
    // 不存在：忽略
  }
}

/**
 * 生成生物识别解锁密钥（已有同名的先删掉），返回公钥（HUKS 导出的 X.509 SubjectPublicKeyInfo DER）base64。
 * 访问控制：指纹或人脸认证通过才能用；新录入生物特征后密钥作废。
 */
export async function createBiometricKey(alias: string): Promise<string> {
  await deleteBiometricKey(alias);
  const props: huks.HuksParam[] = [
    { tag: huks.HuksTag.HUKS_TAG_ALGORITHM, value: huks.HuksKeyAlg.HUKS_ALG_ECC },
    { tag: huks.HuksTag.HUKS_TAG_KEY_SIZE, value: huks.HuksKeySize.HUKS_ECC_KEY_SIZE_256 },
    { tag: huks.HuksTag.HUKS_TAG_PURPOSE, value: huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_SIGN | huks.HuksKeyPurpose.HUKS_KEY_PURPOSE_VERIFY },
    { tag: huks.HuksTag.HUKS_TAG_DIGEST, value: huks.HuksKeyDigest.HUKS_DIGEST_SHA256 },
    {
      tag: huks.HuksTag.HUKS_TAG_USER_AUTH_TYPE,
      value: huks.HuksUserAuthType.HUKS_USER_AUTH_TYPE_FINGERPRINT | huks.HuksUserAuthType.HUKS_USER_AUTH_TYPE_FACE
    },
    { tag: huks.HuksTag.HUKS_TAG_KEY_AUTH_ACCESS_TYPE, value: huks.HuksAuthAccessType.HUKS_AUTH_ACCESS_INVALID_NEW_BIO_ENROLL },
    { tag: huks.HuksTag.HUKS_TAG_CHALLENGE_TYPE, value: huks.HuksChallengeType.HUKS_CHALLENGE_TYPE_NORMAL }
  ];
  try {
    await huks.generateKeyItem(alias, { properties: props });
    const r = await huks.exportKeyItem(alias, { properties: [] });
    return b64(r.outData ?? new Uint8Array(0));
  } catch (e) {
    throw new BioError('failed', '生成密钥失败：' + errMsg(e as Object));
  }
}

/** 系统生物识别弹窗：用 HUKS 给的挑战做认证，成功返回认证令牌。 */
function authWithChallenge(challenge: Uint8Array, title: string): Promise<Uint8Array> {
  return new Promise<Uint8Array>((resolve, reject) => {
    const types = availableBioTypes();
    if (types.length === 0) {
      reject(new BioError('unavailable', '生物识别不可用，请改用验证码'));
      return;
    }
    try {
      const param: userAuth.AuthParam = {
        challenge: challenge,
        authType: types,
        authTrustLevel: userAuth.AuthTrustLevel.ATL3
      };
      const widget: userAuth.WidgetParam = { title: title };
      const inst = userAuth.getUserAuthInstance(param, widget);
      inst.on('result', {
        onResult: (r: userAuth.UserAuthResult) => {
          if (r.result === userAuth.UserAuthResultCode.SUCCESS && r.token !== undefined) {
            resolve(r.token);
          } else if (r.result === userAuth.UserAuthResultCode.CANCELED ||
            r.result === userAuth.UserAuthResultCode.CANCELED_FROM_WIDGET) {
            reject(new BioError('cancel', '已取消'));
          } else if (r.result === userAuth.UserAuthResultCode.LOCKED) {
            reject(new BioError('locked', '生物识别已被锁定，请改用验证码'));
          } else if (r.result === userAuth.UserAuthResultCode.NOT_ENROLLED ||
            r.result === userAuth.UserAuthResultCode.TYPE_NOT_SUPPORT ||
            r.result === userAuth.UserAuthResultCode.TRUST_LEVEL_NOT_SUPPORT) {
            reject(new BioError('unavailable', '生物识别不可用，请改用验证码'));
          } else {
            reject(new BioError('failed', '没有通过验证'));
          }
        }
      });
      inst.start();
    } catch (e) {
      reject(new BioError('unavailable', '无法使用生物识别：' + errMsg(e as Object)));
    }
  });
}

/** HUKS 的错：密钥不存在 / 因新录入生物特征作废 */
function huksInvalidated(e: Object): boolean {
  const code = (e as BusinessError).code;
  return code === 12000011 || code === 12000007;
}

/** 生物识别后用密钥签名，返回 DER 编码的 ECDSA 签名 base64。 */
export async function biometricSign(alias: string, data: Uint8Array, title: string): Promise<string> {
  const opts: huks.HuksOptions = { properties: signProps() };
  let session: huks.HuksSessionHandle;
  try {
    session = await huks.initSession(alias, opts);
  } catch (e) {
    if (huksInvalidated(e as Object)) {
      throw new BioError('invalidated', '指纹或人脸有变动，生物识别解锁已失效');
    }
    throw new BioError('failed', '签名失败：' + errMsg(e as Object));
  }
  const challenge = session.challenge ?? new Uint8Array(32);
  let authToken: Uint8Array;
  try {
    authToken = await authWithChallenge(challenge, title);
  } catch (e) {
    try {
      await huks.abortSession(session.handle, opts);
    } catch (_) {
      // 忽略
    }
    throw e as Error;
  }
  try {
    const finish: huks.HuksOptions = { properties: signProps(), inData: data };
    const r = await huks.finishSession(session.handle, finish, authToken);
    return b64(r.outData ?? new Uint8Array(0));
  } catch (e) {
    if (huksInvalidated(e as Object)) {
      throw new BioError('invalidated', '指纹或人脸有变动，生物识别解锁已失效');
    }
    throw new BioError('failed', '签名失败：' + errMsg(e as Object));
  }
}

export function errMsg(e: Object): string {
  const m = (e as Error)?.message;
  return m !== undefined && m.length > 0 ? m : String(e);
}
