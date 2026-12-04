import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { resourceManager } from '@kit.LocalizationKit';
import { CardCache } from './CardCache';
import { GlobalContext } from './GlobalContext';
import { KEY_IS_DARK } from './ImmersiveUtil';
import { Logger } from './Logger';

/** 主题偏好：跟随系统 / 强制深色 / 强制浅色。 */
export const THEME_SYSTEM: string = 'system';
export const THEME_DARK: string = 'dark';
export const THEME_LIGHT: string = 'light';

const KEY_THEME_MODE: string = 'theme_mode';
const THEME_PREF_NAME: string = 'ubaa-theme';

/**
 * 深色模式偏好。
 *
 * 官方约束（`ApplicationContext.setColorMode`，API 11+）：
 * - 必须在 `loadContent()` 完成之后调用，且仅主线程；
 * - 设置应用深浅色后不再订阅系统深浅色变化；「跟随系统」用 `COLOR_MODE_NOT_SET`。
 *
 * 本类同时负责同步 `AppStorage('isDark')` 与桌面卡片色板 —— 前者是页面重绘的
 * 唯一入口，后者是独立进程，必须主应用重新推送 payload 才会换色。
 */
export class ThemeStore {
  private static pref: preferences.Preferences | null = null;

  private static store(): preferences.Preferences | null {
    if (ThemeStore.pref === null) {
      try {
        const context: common.UIAbilityContext = GlobalContext.getContext();
        ThemeStore.pref = preferences.getPreferencesSync(context, { name: THEME_PREF_NAME });
      } catch (error) {
        Logger.error('打开主题偏好存储失败：' + (error as Error).message);
        return null;
      }
    }
    return ThemeStore.pref;
  }

  /** 读取用户偏好，缺省跟随系统。 */
  static getMode(): string {
    const store: preferences.Preferences | null = ThemeStore.store();
    if (store === null) {
      return THEME_SYSTEM;
    }
    try {
      const value: string = store.getSync(KEY_THEME_MODE, THEME_SYSTEM) as string;
      if (value === THEME_DARK || value === THEME_LIGHT || value === THEME_SYSTEM) {
        return value;
      }
    } catch (error) {
      Logger.error('读取主题偏好失败：' + (error as Error).message);
    }
    return THEME_SYSTEM;
  }

  static setMode(mode: string): void {
    const store: preferences.Preferences | null = ThemeStore.store();
    if (store === null) {
      return;
    }
    try {
      store.putSync(KEY_THEME_MODE, mode);
      store.flush().catch((error: Error) => {
        Logger.warn('主题偏好落盘失败：' + error.message);
      });
    } catch (error) {
      Logger.error('写入主题偏好失败：' + (error as Error).message);
    }
  }

  static displayName(mode: string): string {
    if (mode === THEME_DARK) {
      return '开启';
    }
    if (mode === THEME_LIGHT) {
      return '关闭';
    }
    return '跟随系统';
  }

  static modeAt(index: number): string {
    if (index === 1) {
      return THEME_DARK;
    }
    if (index === 2) {
      return THEME_LIGHT;
    }
    return THEME_SYSTEM;
  }

  static indexOf(mode: string): number {
    if (mode === THEME_DARK) {
      return 1;
    }
    if (mode === THEME_LIGHT) {
      return 2;
    }
    return 0;
  }

  /** 跟随系统时读系统配置；固定模式直接按偏好返回。 */
  static resolveIsDark(mode: string, context: common.Context): boolean {
    if (mode === THEME_DARK) {
      return true;
    }
    if (mode === THEME_LIGHT) {
      return false;
    }
    try {
      const cfg = context.resourceManager.getConfigurationSync();
      return cfg.colorMode === resourceManager.ColorMode.DARK;
    } catch (error) {
      Logger.warn('读取系统深浅色失败：' + (error as Error).message);
      return false;
    }
  }

  /** 真正应用主题：必须在 `loadContent` 之后调用。 */
  static apply(mode: string, context: common.Context): void {
    ThemeStore.setMode(mode);
    ThemeStore.applyColorMode(mode, context);
  }

  /** 冷启动恢复偏好，不重复写盘。 */
  static restoreOnStart(context: common.Context): void {
    ThemeStore.applyColorMode(ThemeStore.getMode(), context);
  }

  private static applyColorMode(mode: string, context: common.Context): void {
    let colorMode: ConfigurationConstant.ColorMode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    if (mode === THEME_DARK) {
      colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } else if (mode === THEME_LIGHT) {
      colorMode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    }
    try {
      context.getApplicationContext().setColorMode(colorMode);
      Logger.info('应用深浅色=' + ThemeStore.displayName(mode));
    } catch (error) {
      Logger.warn('设置应用深浅色失败：' + (error as Error).message);
    }
    // setColorMode 触发的配置更新可能晚于本页首帧，这里直接写全局标记保证同步重绘。
    ThemeStore.syncGlobalState(ThemeStore.resolveIsDark(mode, context), context);
  }

  /** 系统深浅色变化时调用：仅跟随系统模式才接受，固定模式忽略。 */
  static onSystemConfigChanged(systemDark: boolean, context: common.Context): void {
    if (ThemeStore.getMode() !== THEME_SYSTEM) {
      return;
    }
    ThemeStore.syncGlobalState(systemDark, context);
  }

  private static syncGlobalState(dark: boolean, context: common.Context): void {
    const changed: boolean = dark !== CardCache.darkHint;
    CardCache.darkHint = dark;
    AppStorage.setOrCreate(KEY_IS_DARK, dark);
    if (!changed) {
      return;
    }
    try {
      CardCache.pushAll(context);
      Logger.info('深浅色=' + (dark ? '深色' : '浅色') + '，桌面卡片已重新推送');
    } catch (error) {
      Logger.warn('切换主题后推送卡片失败：' + (error as Error).message);
    }
  }
}
