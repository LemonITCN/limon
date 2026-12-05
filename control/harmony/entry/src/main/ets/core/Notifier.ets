import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Notification } from '../model/Types';

/** 系统通知（NotificationKit 本地通知），点击打开对应会话（EntryAbility.onNewWant 读 sessionId）。 */
export class Notifier {
  private static context: common.UIAbilityContext | null = null;
  private static nextId: number = 1;

  static init(context: common.UIAbilityContext): void {
    Notifier.context = context;
  }

  /** 第一次登录后请求通知权限（系统弹窗，用户拒绝也不影响使用）。 */
  static async requestPermission(): Promise<void> {
    const ctx = Notifier.context;
    if (ctx === null) {
      return;
    }
    try {
      const enabled = await notificationManager.isNotificationEnabled();
      if (!enabled) {
        await notificationManager.requestEnableNotification(ctx);
      }
    } catch (e) {
      hilog.warn(0x4c4d, 'Limon', 'request notification permission failed');
    }
  }

  static async publish(n: Notification): Promise<void> {
    const ctx = Notifier.context;
    if (ctx === null) {
      return;
    }
    try {
      const id = Notifier.nextId++;
      const sid = n.session_id ?? '';
      const info: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: ctx.abilityInfo.bundleName,
            abilityName: ctx.abilityInfo.name,
            parameters: { 'limon.sessionId': sid }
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
          normal: { title: n.title, text: n.body.length > 0 ? n.body : n.title }
        },
        wantAgent: agent
      };
      await notificationManager.publish(req);
    } catch (e) {
      hilog.warn(0x4c4d, 'Limon', 'publish notification failed');
    }
  }
}
