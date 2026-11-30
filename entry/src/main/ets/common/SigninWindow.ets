import { DateUtil } from './DateUtil';
import { SigninClass } from '../model/ApiTypes';

/**
 * 课堂签到的时间窗判定 —— 主页「今日课程」签到按钮 与「课堂签到」页的**唯一口径**。
 *
 * ## 为什么抽出来
 *
 * 2026-11-30 之前两处各写了一套：
 * - 签到页用 iclass 完整时间串，课前 5 分钟 → 上课后 30 分钟（下课截断，上游 2.0.3 口径）；
 * - 主页用教务 `HH:mm` 分节时间，课前 10 分钟（注释还写 15）→ 下课。
 *
 * 结果就是「主页能点、签到页说未开始」的自相矛盾；11-25 真机在非窗口时段点了一次，
 * 上游回 `ERRCODE=121 / 签到时间有误`。两处必须共用同一份判定和同一份 iclass 时间数据。
 *
 * ## 窗口定义（上游 2.0.3 裁决）
 *
 * - 页内直接签到：**课前 5 分钟 → 上课后 30 分钟**，若该课更早下课则按下课截断；
 * - 扫码签到：课前 10 分钟 → 下课（比直接签到宽，两套不混用）。
 *
 * 时间解析不出来（上游没给）时一律放行 —— 宁可让用户点一次被拒，也别凭空拦死。
 */

/** 页内直接签到的提前量。 */
export const SIGNIN_EARLY_MS: number = 5 * 60 * 1000;
/** 直接签到在上课后多久截止（更早下课则按下课截断）。 */
export const SIGNIN_LATE_MS: number = 30 * 60 * 1000;
/** 扫码签到的提前量：课前 10 分钟 → 下课。 */
export const QR_EARLY_MS: number = 10 * 60 * 1000;

/** 一门课「现在能不能点」的结论（只用于展示，不改变上游语义）。 */
export enum SigninPhase {
  /** 时间窗内（含提前量）：给按钮。 */
  OPEN,
  /** 还没到上课时间：灰态「未开始」。 */
  UPCOMING,
  /** 直接签到窗口已过（上课后 30 分钟或已下课）：灰态「签到截止 / 已结束」。 */
  ENDED
}

/**
 * 用 iclass 的完整时间串判断「页内直接签到」处于哪个阶段。
 *
 * `beginTime` / `endTime` 来自 `SigninClass.classBeginTime` / `classEndTime`
 * （`yyyy-MM-dd HH:mm:ss`），不是教务的 `HH:mm` 分节时间 —— 网关与上游按这套判窗。
 */
export function signinPhaseOf(item: SigninClass, nowMs: number): SigninPhase {
  const begin: Date | null = DateUtil.parseDateTime(item.classBeginTime);
  const end: Date | null = DateUtil.parseDateTime(item.classEndTime);
  if (begin !== null) {
    const beginMs: number = begin.getTime();
    if (nowMs < beginMs - SIGNIN_EARLY_MS) {
      return SigninPhase.UPCOMING;
    }
    let deadlineMs: number = beginMs + SIGNIN_LATE_MS;
    if (end !== null && end.getTime() < deadlineMs) {
      deadlineMs = end.getTime();
    }
    if (nowMs > deadlineMs) {
      return SigninPhase.ENDED;
    }
    return SigninPhase.OPEN;
  }
  if (end !== null && nowMs > end.getTime()) {
    return SigninPhase.ENDED;
  }
  return SigninPhase.OPEN;
}

/** 二维码窗口：课前 10 分钟 → 下课（比直接签到宽）。 */
export function qrPhaseOf(item: SigninClass, nowMs: number): SigninPhase {
  const begin: Date | null = DateUtil.parseDateTime(item.classBeginTime);
  const end: Date | null = DateUtil.parseDateTime(item.classEndTime);
  if (begin !== null && nowMs < begin.getTime() - QR_EARLY_MS) {
    return SigninPhase.UPCOMING;
  }
  if (end !== null && nowMs > end.getTime()) {
    return SigninPhase.ENDED;
  }
  return SigninPhase.OPEN;
}
