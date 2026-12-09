// 第 3 阶段的纯逻辑：定时计划（描述、还原、生成、Cron 下几次）、智能体 / 任务 / 记忆等模型解析。
import 'package:flutter_test/flutter_test.dart';
import 'package:limon/models/models.dart';
import 'package:limon/pages/schedule.dart';

void main() {
  final now = DateTime(2026, 12, 9, 15, 30); // 周三

  group('describeSchedule', () {
    String d(String expr) => describeSchedule(TaskSchedule.cron(expr), now: now);

    test('cron 常见写法', () {
      expect(d('0 9 * * *'), '每天 09:00');
      expect(d('30 8 * * 1-5'), 'Cron 30 8 * * 1-5');
      expect(d('30 8 * * 1,2,3,4,5'), '工作日 08:30');
      expect(d('0 10 * * 0,6'), '周末 10:00');
      expect(d('0 10 * * 6,7'), '周末 10:00');
      expect(d('5 9 * * 1,3'), '每周一、三 09:05');
      expect(d('0 9 * * 0,1,2,3,4,5,6'), '每天 09:00');
      expect(d('0 * * * *'), '每小时整点');
      expect(d('15 * * * *'), '每小时第 15 分');
      expect(d('*/10 9-18 * * *'), 'Cron */10 9-18 * * *');
    });

    test('间隔与一次', () {
      expect(describeSchedule(const TaskSchedule.interval(30), now: now), '每 30 分钟');
      expect(describeSchedule(const TaskSchedule.interval(120), now: now), '每 2 小时');
      expect(describeSchedule(TaskSchedule.once(DateTime(2026, 12, 12, 8, 0).millisecondsSinceEpoch), now: now), '12月12日 08:00 一次');
      expect(describeSchedule(TaskSchedule.once(DateTime(2027, 1, 2, 8, 0).millisecondsSinceEpoch), now: now), '2027年1月2日 08:00 一次');
    });
  });

  group('PlanState', () {
    test('还原后再生成得到同一个表达式', () {
      for (final e in ['0 9 * * *', '30 7 * * 1,3,5', '15 * * * *', '*/5 * * * *']) {
        final p = PlanState.from(TaskSchedule.cron(e, tz: 'Asia/Shanghai'), now: now);
        final (s, err) = p.build(tz: 'Asia/Shanghai');
        expect(err, isNull);
        expect(s!.expr, e);
        expect(s.tz, 'Asia/Shanghai');
      }
    });

    test('识别种类', () {
      expect(PlanState.from(const TaskSchedule.cron('0 9 * * *'), now: now).kind, PlanKind.daily);
      expect(PlanState.from(const TaskSchedule.cron('0 9 * * 1'), now: now).kind, PlanKind.weekly);
      expect(PlanState.from(const TaskSchedule.cron('0 * * * *'), now: now).kind, PlanKind.hourly);
      expect(PlanState.from(const TaskSchedule.cron('0 9 1 * *'), now: now).kind, PlanKind.cron);
      expect(PlanState.from(const TaskSchedule.interval(45), now: now).intervalText, '45');
    });

    test('周日写 7 还原成 0', () {
      final p = PlanState.from(const TaskSchedule.cron('0 9 * * 7'), now: now);
      expect(p.weekdays, {0});
    });

    test('填错给出提示', () {
      final p = PlanState(now: now)
        ..kind = PlanKind.weekly
        ..weekdays = {};
      expect(p.build(tz: '').$2, '请选择星期几');
      p
        ..kind = PlanKind.interval
        ..intervalText = '3';
      expect(p.build(tz: '').$2, '间隔至少 5 分钟');
      p
        ..kind = PlanKind.cron
        ..cron = ' ';
      expect(p.build(tz: '').$2, '请填写 Cron 表达式');
      p.cron = '61 * * * *';
      expect(p.build(tz: '').$2, 'Cron 表达式不对');
    });

    test('一次：默认下一个整点', () {
      final p = PlanState(now: now)..kind = PlanKind.once;
      expect(p.onceAt, DateTime(2026, 12, 9, 16));
      expect(p.build(tz: '').$1!.at, DateTime(2026, 12, 9, 16).millisecondsSinceEpoch);
    });

    test('每周按编号排序', () {
      final p = PlanState(now: now)
        ..kind = PlanKind.weekly
        ..weekdays = {5, 1, 0}
        ..hour = 8
        ..minute = 30;
      expect(p.build(tz: '').$1!.expr, '30 8 * * 0,1,5');
    });
  });

  group('CronExpr', () {
    test('解析失败', () {
      for (final e in ['', '* * * *', '60 * * * *', '* 24 * * *', '* * 0 * *', '* * * 13 *', 'a b c d e', '*/0 * * * *']) {
        expect(CronExpr.parse(e), isNull, reason: e);
      }
    });

    test('每天 9 点', () {
      expect(CronExpr.parse('0 9 * * *')!.next(now, 3), [DateTime(2026, 12, 10, 9), DateTime(2026, 12, 11, 9), DateTime(2026, 12, 12, 9)]);
    });

    test('工作日、步长与范围', () {
      // 12-09 是周三
      expect(CronExpr.parse('0 9 * * 1-5')!.next(now, 3), [DateTime(2026, 12, 10, 9), DateTime(2026, 12, 11, 9), DateTime(2026, 12, 14, 9)]);
      expect(CronExpr.parse('*/20 15-16 * * *')!.next(now, 3), [DateTime(2026, 12, 9, 15, 40), DateTime(2026, 12, 9, 16), DateTime(2026, 12, 9, 16, 20)]);
    });

    test('名字与 7 = 周日', () {
      expect(CronExpr.parse('0 8 * * SUN')!.next(now, 1), [DateTime(2026, 12, 13, 8)]);
      expect(CronExpr.parse('0 8 * * 7')!.next(now, 1), [DateTime(2026, 12, 13, 8)]);
      expect(CronExpr.parse('0 0 1 JAN *')!.next(now, 1), [DateTime(2027, 1, 1)]);
    });

    test('日和周都限定时任一满足即可', () {
      // 每月 15 日或每周一
      expect(CronExpr.parse('0 9 15 * 1')!.next(now, 3), [DateTime(2026, 12, 14, 9), DateTime(2026, 12, 15, 9), DateTime(2026, 12, 21, 9)]);
    });
  });

  test('localTzName 给出 IANA 名或空', () {
    final n = localTzName(DateTime.now());
    expect(n.isEmpty || n.contains('/'), isTrue);
  });

  group('模型解析', () {
    test('AgentInput 往返；mcp / skills 为 null 表示全部', () {
      final j = {
        'name': '运维',
        'icon': 'server',
        'color': 'green',
        'description': 'd',
        'prompt': 'p',
        'model': {'provider_id': 'p1', 'model_id': 'm1'},
        'permission': 'confirm',
        'capabilities': {'computer': true, 'web': false, 'draw': true, 'memory': false},
        'mcp': null,
        'skills': ['k1'],
        'workers': ['w1'],
        'greeting': 'hi',
        'examples': ['a', 'b'],
        'all_users': true,
        'users': <String>[],
      };
      final a = AgentInput.fromJson(j);
      expect(a.mcp, isNull);
      expect(a.skills, ['k1']);
      expect(a.capabilities.web, isFalse);
      expect(a.permission, Permission.confirm);
      expect(a.model, const ModelRef('p1', 'm1'));
      final back = a.toJson();
      expect(back['mcp'], isNull);
      expect(back['skills'], ['k1']);
      expect(back['examples'], ['a', 'b']);
      expect((back['capabilities'] as Map)['memory'], false);
      // copy 是深拷贝
      final c = a.copy()..workers.add('w2');
      expect(a.workers, ['w1']);
      expect(c.workers, ['w1', 'w2']);
    });

    test('AgentDef 系统 / 我的', () {
      final g = AgentDef.fromJson({'id': 'g', 'scope': 'global', 'name': 'x'});
      expect(g.isSystem, isTrue);
      final u = AgentDef.fromJson({'id': 'u', 'scope': 'user', 'editable': true, 'name': 'y'});
      expect(u.isSystem, isFalse);
      expect(u.name, 'y');
    });

    test('Skill 名字校验', () {
      expect(Skill.validName('weekly-report'), isTrue);
      expect(Skill.validName('a1'), isTrue);
      expect(Skill.validName('Weekly'), isFalse);
      expect(Skill.validName('a b'), isFalse);
      expect(Skill.validName(''), isFalse);
    });

    test('TaskInput 往返', () {
      final raw = {
        'name': 't',
        'workers': ['w1'],
        'model': {'provider_id': 'p', 'model_id': 'm'},
        'prompt': 'x',
        'permission': 'readonly',
        'disabled_mcp': ['m3'],
        'schedule': {'kind': 'cron', 'expr': '0 9 * * 1', 'tz': 'Asia/Shanghai'},
        'missed': 'skip',
        'reuse_session': true,
        'notify': {'on_success': true, 'on_failure': false},
        'enabled': false,
      };
      final t = TaskInput.fromTask(LimonTask(id: 't1', raw: raw));
      final j = t.toJson();
      expect(j['schedule'], {'kind': 'cron', 'expr': '0 9 * * 1', 'tz': 'Asia/Shanghai'});
      expect(j['missed'], 'skip');
      expect(j['reuse_session'], true);
      expect(j['notify'], {'on_success': true, 'on_failure': false});
      expect(j['enabled'], false);
      expect(j['disabled_mcp'], ['m3']);
      expect(j['permission'], 'readonly');
    });

    test('记忆设置、邮件通知、文件列表', () {
      final m = MemorySettingsInfo.fromJson({'auto': false, 'background': true, 'server_enabled': true, 'server_background': false});
      expect(m.auto, isFalse);
      expect(m.serverBackground, isFalse);
      final e = EmailPrefs.fromJson({'task_done': true, 'confirm': true});
      expect(e.copyWith(confirm: false).toJson(), {'task_done': true, 'task_failed': false, 'confirm': false, 'session_error': false});
      final l = FsListing.fromJson({
        'path': 'C:\\Users',
        'parent': 'C:\\',
        'entries': [
          {'name': 'alice', 'path': 'C:\\Users\\alice', 'is_dir': true},
        ],
        'home': 'C:\\Users\\alice',
      });
      expect(l.parent, 'C:\\');
      expect(l.entries.single.isDir, isTrue);
      expect(FsListing.fromJson({'path': '', 'entries': []}).parent, isNull);
    });
  });
}
