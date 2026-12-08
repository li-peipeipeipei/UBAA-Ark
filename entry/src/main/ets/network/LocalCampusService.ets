import { Logger } from '../common/Logger';
import { ApiError } from './ApiError';
import { UpstreamClient, UpstreamResponse, resolveLocation } from './UpstreamClient';
import { LocalWebVpn } from './LocalWebVpn';
import { TokenStore } from './TokenStore';
import { CampusAmount, NetworkProductUsage, NetworkUsage } from '../model/ApiTypes';

/**
 * 网费流量查询（自助服务 `zfw.buaa.edu.cn` 的只读流量表）。
 *
 * ## 上游从哪来
 *
 * 对齐上游 UBAA 2.0 的 `crates/ubaa_core/src/features/campus/`（`network.rs` + `parser.rs`）。
 * 上游是 Rust + Flutter，鸿蒙侧只是 Flutter 壳，代码不可复用，这里按协议契约重写。
 *
 * ## 链路
 *
 * 1. 逐跳走 `https://zfw.buaa.edu.cn/sso/cas/index`，直到落在 `/pay/card`
 *    （与评教/财务同一套逐跳做法：跨域自动跟随会把 Cookie 归错域）。
 * 2. GET `https://zfw.buaa.edu.cn/home`，Referer 用 `/pay/card`。
 * 3. 从返回 HTML 里解析流量表。
 *
 * ## 解析为什么手写而不用 DOM 库
 *
 * ArkTS 没有 HTML 解析库。上游用 `scraper`（CSS 选择器）并处理了嵌套表格，
 * 而真实页面（见上游 `fixtures/readonly/campus/network.html`）结构是：
 * 先一个干扰用的单列表格，再一个 `class="kv-grid-table table"` 的目标表；
 * 表头与单元格都带 `data-col-seq`，靠它对齐列而不是靠列序。
 * 这里照这个结构做**带校验的字符串解析**：任何一处对不上就报「页面结构异常」，
 */

const NETWORK_LOGIN: string = 'https://zfw.buaa.edu.cn/sso/cas/index';
const NETWORK_HOME: string = 'https://zfw.buaa.edu.cn/home';
const NETWORK_PAGE: string = 'https://zfw.buaa.edu.cn/pay/card';

/** CAS 激活最多跟几跳（上游写 10）。 */
const MAX_HOPS: number = 10;

/** 流量表的四个列名（与上游 `LABELS` 完全一致，顺序不重要，靠 data-col-seq 对齐）。 */
const LABEL_PRODUCT: string = '产品名称';
const LABEL_USED: string = '已用流量';
const LABEL_FREE: string = '免费流量剩余(不含套餐)';
const LABEL_BILLABLE: string = '计费流量剩余(不含套餐)';

/** `90.001G` / `0byte` / `512M`。 */
const TRAFFIC_PATTERN: RegExp = new RegExp('^([0-9]+(?:\\.[0-9]+)?)(byte|[KMGT])$');

/** 去标签、去所有空白、全角括号转半角 —— 与上游 `text()` 对齐。 */
function cellText(html: string): string {
  const noTags: string = html.replace(/<[^>]*>/g, '');
  const compact: string = noTags.replace(/\s+/g, '');
  return compact.replace(/（/g, '(').replace(/）/g, ')');
}

/** `data-col-seq="7"` 的取值正则（模块级常量，避免逐格 new RegExp）。 */
const COL_SEQ_PATTERN: RegExp = /data-col-seq\s*=\s*"([^"]*)"/;

/** 从属性串里取 `data-col-seq` 的值（表头与每个单元格都会调，高频路径）。 */
function colSeqOf(attrs: string): string {
  const found: RegExpMatchArray | null = attrs.match(COL_SEQ_PATTERN);
  return found === null || found.length < 2 ? '' : found[1];
}

/** 逻辑地址是否落在 host + path 上。 */
function isAt(logicalUrl: string, host: string, path: string): boolean {
  const marker: string = '://' + host + path;
  const at: number = logicalUrl.indexOf(marker);
  if (at < 0) {
    return false;
  }
  const rest: string = logicalUrl.substring(at + marker.length);
  return rest.length === 0 || rest.startsWith('/') || rest.startsWith('?');
}

function isSso(logicalUrl: string): boolean {
  return logicalUrl.indexOf('sso.buaa.edu.cn') >= 0;
}

/** 流量串 → `CampusAmount`；格式不符返回 null（上层据此判定「页面结构异常」）。 */
function amountOf(raw: string): CampusAmount | null {
  const found: RegExpMatchArray | null = raw.match(TRAFFIC_PATTERN);
  if (found === null || found.length < 3) {
    return null;
  }
  return { value: found[1], unit: found[2] };
}

function invalid(): ApiError {
  return new ApiError(502, 'campus_error', '网费页面结构异常，请稍后重试');
}

/* ==================== 套餐合并（上游 `features/campus/packages.rs`） ==================== */

/** 流量单位的档位（1024 进制）。上游 `packages::UNITS`。 */
const UNIT_RANK: string[] = ['byte', 'K', 'M', 'G', 'T'];

/** 套餐子表的列名。 */
const LABEL_PKG_NAME: string = '套餐名称';
const LABEL_PKG_STAT: string = '统计';
/** 套餐按钮上的可读流量前缀。 */
const PKG_FLOW_PREFIX: string = '可用流量：';

/**
 * 栈式切分一行里的 `<td>`，返回 `data-col-seq` → **原始 HTML**。
 *
 * ⚠️ 不能用正则：产品行里嵌套着套餐子表
 * （`<td>…<table>…<td>…</td>…</table>…</td>`），
 * 非贪婪正则会在内层 `</td>` 处提前收尾，把子表整段截断。
 * 这里按标签配对做深度计数，能取到每个 `<td>` 的完整内容。
 */
function splitCells(row: string): Map<string, string> {
  const cells: Map<string, string> = new Map<string, string>();
  const n: number = row.length;
  let i: number = 0;
  while (i < n) {
    const lt: number = row.indexOf('<td', i);
    if (lt < 0) {
      break;
    }
    // 排除 `<tdx` 之类：后面必须是空白或 `>`
    const after: string = lt + 3 < n ? row.charAt(lt + 3) : ' ';
    if (after !== '>' && after !== ' ') {
      i = lt + 3;
      continue;
    }
    const gt: number = row.indexOf('>', lt);
    if (gt < 0) {
      break;
    }
    const seq: string = colSeqOf(row.substring(lt + 3, gt));
    let depth: number = 1;
    let p: number = gt + 1;
    let end: number = -1;
    while (p < n) {
      const nextLt: number = row.indexOf('<', p);
      if (nextLt < 0) {
        break;
      }
      if (row.indexOf('<td', nextLt) === nextLt) {
        const c: string = nextLt + 3 < n ? row.charAt(nextLt + 3) : ' ';
        if (c === '>' || c === ' ') {
          depth++;
          p = nextLt + 3;
          continue;
        }
      }
      if (row.indexOf('</td', nextLt) === nextLt) {
        depth--;
        if (depth === 0) {
          end = nextLt;
          break;
        }
        p = nextLt + 4;
        continue;
      }
      p = nextLt + 1;
    }
    if (end < 0) {
      break;
    }
    if (seq.length > 0 && !cells.has(seq)) {
      cells.set(seq, row.substring(gt + 1, end));
    }
    i = end + 5;
  }
  return cells;
}

/**
 * 栈式切出 `html` 里 `tag` 的**顶层**出现：嵌套的同名标签被吞进父片段，不单独切出。
 *
 * ⚠️ 不能用非贪婪正则：产品行的 `<td>` 里嵌着套餐子表（`<table>` / `<tr>` / `<td>` 全套），
 * 正则 `/<tr…>[\s\S]*?<\/tr>/` 会在子表第一个 `</tr>` 处收尾，把外层产品行截断。
 * 这与上游 Rust 的 `tbody > tr` + `belongs_to_table`（只取直接子行）语义一致。
 */
function topLevelTags(html: string, tag: string): string[] {
  const out: string[] = [];
  const open: string = '<' + tag;
  const close: string = '</' + tag + '>';
  const openLen: number = open.length;
  const closeLen: number = close.length;
  const n: number = html.length;
  let i: number = 0;
  while (i < n) {
    const start: number = html.indexOf(open, i);
    if (start < 0) {
      break;
    }
    const after: string = start + openLen < n ? html.charAt(start + openLen) : '>';
    if (after !== '>' && after !== ' ' && after !== '\t' && after !== '\n' && after !== '\r') {
      i = start + openLen;
      continue;
    }
    const openEnd: number = html.indexOf('>', start);
    if (openEnd < 0) {
      break;
    }
    let depth: number = 1;
    let p: number = openEnd + 1;
    let end: number = -1;
    while (p < n) {
      const nextClose: number = html.indexOf(close, p);
      if (nextClose < 0) {
        break;
      }
      const nextOpen: number = html.indexOf(open, p);
      if (nextOpen >= 0 && nextOpen < nextClose) {
        const c: string = nextOpen + openLen < n ? html.charAt(nextOpen + openLen) : '>';
        if (c === '>' || c === ' ' || c === '\t' || c === '\n' || c === '\r') {
          depth++;
          p = nextOpen + openLen;
          continue;
        }
      }
      depth--;
      if (depth === 0) {
        end = nextClose + closeLen;
        break;
      }
      p = nextClose + closeLen;
    }
    if (end < 0) {
      break;
    }
    out.push(html.substring(start, end));
    i = end;
  }
  return out;
}

/** 取某段 HTML 里第一个 `<button>…</button>` 的纯文本。 */
function buttonText(html: string): string {
  const found: RegExpMatchArray | null = html.match(/<button[^>]*>([\s\S]*?)<\/button>/);
  return found === null ? '' : cellText(found[1]);
}

/**
 * 解析产品单元格里的嵌套套餐子表，取出各套餐的「可用流量」。
 *
 * 上游 `packages::free_remaining`：
 * - 子表表头必须有「套餐名称」列，且「统计」列**恰好一个**；
 * - 每行取「统计」列单元格里 `<button>` 文本，以「可用流量：」开头的**恰好一个**。
 *
 * ⚠️ 这里**放宽了失败处理**：任何一步不符就返回空数组（即不合并、显示页面原值）。
 * 上游是直接报错终止，但那需要真实样本保证格式稳定；我们没有 fixture，
 * 宁可「少合并」也绝不能「错算」—— 显示原值最多不准确，算错会误导用户。
 */
function packageFlows(cellHtml: string): CampusAmount[] {
  const out: CampusAmount[] = [];
  const tables: RegExpMatchArray | null = cellHtml.match(/<table[^>]*>[\s\S]*?<\/table>/g);
  if (tables === null) {
    return out;
  }
  for (let t = 0; t < tables.length; t++) {
    const table: string = tables[t];
    const thead: RegExpMatchArray | null = table.match(/<thead[^>]*>([\s\S]*?)<\/thead>/);
    if (thead === null) {
      continue;
    }
    const ths: RegExpMatchArray | null = thead[1].match(/<th([^>]*)>([\s\S]*?)<\/th>/g);
    if (ths === null) {
      continue;
    }
    let hasName: boolean = false;
    let statSeq: string = '';
    for (let i = 0; i < ths.length; i++) {
      const open: RegExpMatchArray | null = ths[i].match(/^<th([^>]*)>/);
      if (open === null) {
        continue;
      }
      const label: string = cellText(ths[i]);
      if (label === LABEL_PKG_NAME) {
        hasName = true;
      }
      if (label === LABEL_PKG_STAT) {
        const seq: string = colSeqOf(open[1]);
        if (statSeq.length > 0 && statSeq !== seq) {
          return out; // 「统计」列重复，放弃合并
        }
        statSeq = seq;
      }
    }
    if (!hasName || statSeq.length === 0) {
      continue;
    }
    const tbody: RegExpMatchArray | null = table.match(/<tbody[^>]*>([\s\S]*?)<\/tbody>/);
    if (tbody === null) {
      continue;
    }
    const trs: RegExpMatchArray | null = tbody[1].match(/<tr[^>]*>[\s\S]*?<\/tr>/g);
    if (trs === null) {
      continue;
    }
    for (let r = 0; r < trs.length; r++) {
      const cells: Map<string, string> = splitCells(trs[r]);
      const statCell: string | undefined = cells.get(statSeq);
      if (statCell === undefined) {
        continue;
      }
      // 该单元格里找「可用流量：xxx」的按钮（可能有多个，只认恰好一个）
      const buttons: RegExpMatchArray | null = statCell.match(/<button[^>]*>[\s\S]*?<\/button>/g);
      if (buttons === null) {
        continue;
      }
      let matched: string = '';
      let count: number = 0;
      for (let b = 0; b < buttons.length; b++) {
        const text: string = buttonText(buttons[b]);
        if (text.indexOf(PKG_FLOW_PREFIX) === 0) {
          matched = text.substring(PKG_FLOW_PREFIX.length);
          count++;
        }
      }
      if (count !== 1) {
        continue; // 与上游一致：恰好一个才算数
      }
      const flow: CampusAmount | null = amountOf(matched.trim());
      if (flow === null) {
        continue;
      }
      out.push(flow);
    }
  }
  return out;
}

/**
 * 把多个流量值按 1024 进制折算到**最大单位**后相加（上游汇总逻辑）。
 *
 * 单位或数值不认识时放弃合并，返回第一个值 —— 不算错比算得全更重要。
 */
function sumAmounts(list: CampusAmount[]): CampusAmount {
  if (list.length === 0) {
    throw invalid();
  }
  if (list.length === 1) {
    return list[0];
  }
  let maxRank: number = 0;
  const ranks: number[] = [];
  const values: number[] = [];
  for (let i = 0; i < list.length; i++) {
    const rank: number = UNIT_RANK.indexOf(list[i].unit);
    const value: number = parseFloat(list[i].value);
    if (rank < 0 || isNaN(value)) {
      return list[0];
    }
    ranks.push(rank);
    values.push(value);
    if (rank > maxRank) {
      maxRank = rank;
    }
  }
  let sum: number = 0;
  for (let i = 0; i < values.length; i++) {
    sum += values[i] / Math.pow(1024, maxRank - ranks[i]);
  }
  // 最多六位小数，去掉末尾无意义的 0 与小数点
  let text: string = sum.toFixed(6);
  while (text.length > 1 && text.charAt(text.length - 1) === '0') {
    text = text.substring(0, text.length - 1);
  }
  if (text.charAt(text.length - 1) === '.') {
    text = text.substring(0, text.length - 1);
  }
  return { value: text, unit: UNIT_RANK[maxRank] } as CampusAmount;
}

export class LocalCampusService {
  private static activated: boolean = false;

  /** 退出登录时清状态。 */
  static reset(): void {
    LocalCampusService.activated = false;
  }

  /* ------------------------------ 对外 ------------------------------ */

  static async fetchNetworkUsage(): Promise<NetworkUsage> {
    await LocalCampusService.ensureActivated();
    const headers: Record<string, string> = {};
    headers['Referer'] = await LocalWebVpn.rewrite(NETWORK_PAGE, TokenStore.getConnectionMode());
    const response: UpstreamResponse = await UpstreamClient.get(NETWORK_HOME, false, headers);
    if (response.status === 401 || response.status === 403) {
      // 会话在激活后立刻又失效：清标记，让下次重新走一遍
      LocalCampusService.activated = false;
      throw new ApiError(401, 'invalid_token', '网费服务会话已失效，请重新登录后再试');
    }
    if (!response.isOk()) {
      // ⚠️ 任何非 2xx 都要清标记：会话过期时上游回的是 **302 跳登录页**（不是 401/403），
      // 只清 401/403 的话 `activated` 会一直留着 true，`ensureActivated` 此后永久短路，
      // 用户每次进网费页都报「HTTP 302」且再也不会重试 —— 只能杀进程。
      LocalCampusService.activated = false;
      throw new ApiError(response.status, 'campus_error',
        '网费页面加载失败（HTTP ' + response.status + '），请稍后重试');
    }
    const products: NetworkProductUsage[] = LocalCampusService.parseTraffic(response.body);
    Logger.info('网费流量解析完成：' + products.length + ' 个产品');
    return { products: products, fetchedAt: Date.now() };
  }

  /* ------------------------------ 解析 ------------------------------ */

  /**
   * 解析流量表。
   *
   * 步骤与上游 `traffic()` 一一对应：
   *   1. 逐个 `<table>` 找表头含「已用流量」的那张（干扰表要被跳过）；
   *   2. 表头的 `data-col-seq` 必须齐四个列名且互不重复，否则结构异常；
   *   3. `tbody > tr` 的每个 `td[data-col-seq]` 按 seq 归列；
   *   4. 产品名非空、流量值必须匹配 `数字+单位`，否则整体判结构异常。
   *
   * **任何一步对不上都抛错，绝不「跳过坏行继续显示」** —— 网费是账单类数据，
   * 显示一个猜出来的数比报错更糟。
   */
  private static parseTraffic(html: string): NetworkProductUsage[] {
    const tables: string[] = topLevelTags(html, 'table');
    Logger.info('网费诊断2 tables=' + tables.length.toString());
    if (tables.length === 0) {
      throw invalid();
    }
    for (let t = 0; t < tables.length; t++) {
      const table: string = tables[t];
      const columns: Map<string, string> | null = LocalCampusService.headerColumns(table);
      if (columns === null) {
        continue;
      }
      const rows: string[] = LocalCampusService.rowBodies(table);
      Logger.info('网费诊断2 表' + t.toString() + ' 命中列=' + columns.size.toString() +
        ' 行数=' + rows.length.toString());
      const products: NetworkProductUsage[] = [];
      for (let r = 0; r < rows.length; r++) {
        const cells: Map<string, string> = LocalCampusService.rowCells(rows[r]);
        if (cells.size === 0) {
          continue;
        }
        Logger.info('网费诊断2 行' + r.toString() + ' 格数=' + cells.size.toString() +
          ' 名=' + (cells.get(columns.get(LABEL_PRODUCT) as string) ?? '').substring(0, 30) +
          ' 用=' + (cells.get(columns.get(LABEL_USED) as string) ?? '').substring(0, 20) +
          ' 免=' + (cells.get(columns.get(LABEL_FREE) as string) ?? '').substring(0, 20) +
          ' 计=' + (cells.get(columns.get(LABEL_BILLABLE) as string) ?? '').substring(0, 20));
        const name: string = cells.get(columns.get(LABEL_PRODUCT) as string) ?? '';
        if (name.length === 0 || name.length > 512) {
          throw invalid();
        }
        const used: CampusAmount | null = amountOf(cells.get(columns.get(LABEL_USED) as string) ?? '');
        const free: CampusAmount | null = amountOf(cells.get(columns.get(LABEL_FREE) as string) ?? '');
        const billable: CampusAmount | null =
          amountOf(cells.get(columns.get(LABEL_BILLABLE) as string) ?? '');
        if (used === null || free === null || billable === null) {
          throw invalid();
        }
        /**
         * 「免费流量剩余」要把产品内嵌的套餐可用流量加进去（上游注释：
         * 「在线免费剩余包含套餐可用流量」）。计费剩余**保持原值不合并**。
         *
         * 合并失败就退回页面原值 —— 解析不出套餐子表只是少合并，绝不错算。
         */
        let freeMerged: CampusAmount = free;
        // ⚠️ 上游 `packages::free_remaining(row, base)` 是在**整个产品行**里找嵌套
        // 套餐子表（`product.select(TABLE)`），不是只看「免费剩余」那一格 ——
        // 子表常常挂在「产品名称」那个 <td> 里。只搜一格会漏掉，合并就永远不生效。
        const rowHtml: string = rows[r];
        if (rowHtml.indexOf('<table') >= 0) {
          const flows: CampusAmount[] = packageFlows(rowHtml);
          if (flows.length > 0) {
            const all: CampusAmount[] = [free];
            for (let k = 0; k < flows.length; k++) {
              all.push(flows[k]);
            }
            freeMerged = sumAmounts(all);
          }
        }
        products.push({
          productName: name,
          used: used,
          freeRemaining: freeMerged,
          billableRemaining: billable
        });
      }
      // 找到目标表就返回（同页可能还有套餐子表，上游也只在流量表上取行）
      return products;
    }
    throw invalid();
  }

  /** 读表头；不是目标表返回 null。 */
  private static headerColumns(table: string): Map<string, string> | null {
    const thead: RegExpMatchArray | null = table.match(/<thead[^>]*>([\s\S]*?)<\/thead>/);
    if (thead === null) {
      return null;
    }
    const ths: RegExpMatchArray | null = thead[1].match(/<th([^>]*)>([\s\S]*?)<\/th>/g);
    if (ths === null) {
      return null;
    }
    const columns: Map<string, string> = new Map<string, string>();
    const usedSeq: Set<string> = new Set<string>();
    let isTarget: boolean = false;
    for (let i = 0; i < ths.length; i++) {
      const raw: string = ths[i];
      const open: RegExpMatchArray | null = raw.match(/^<th([^>]*)>/);
      if (open === null) {
        continue;
      }
      const seq: string = colSeqOf(open[1]);
      const label: string = cellText(raw);
      if (label === LABEL_USED) {
        isTarget = true;
      }
      if (label !== LABEL_PRODUCT && label !== LABEL_USED &&
        label !== LABEL_FREE && label !== LABEL_BILLABLE) {
        continue;
      }
      if (seq.length === 0 || usedSeq.has(seq) || columns.has(label)) {
        return null;
      }
      usedSeq.add(seq);
      columns.set(label, seq);
    }
    if (!isTarget || columns.size !== 4) {
      return null;
    }
    return columns;
  }

  /**
   * 取产品表的每个 `<tr>` 片段（含其内嵌套餐子表，整行不截断）。
   *
   * ⚠️ 2026-12-09 修复：原来用 `<tbody>…</tbody>` + `/<tr…>[\s\S]*?<\/tr>/g`，
   * 遇到「产品名称」单元格里的套餐子表时，会在子表的 `</tr>` 处提前收尾，
   * 把外层产品行切碎 → `rowCells` 只拿到半行 → `amountOf` 拿到空串 → 结构异常。
   * 改用栈式 `topLevelTags` 只切顶层 tr，子表整段留在父行里，交给 `packageFlows`。
   */
  private static rowBodies(table: string): string[] {
    return topLevelTags(table, 'tr');
  }

  /**
   * 一行里 `td[data-col-seq]` → seq 到文本的映射。
   *
   * ⚠️ 2026-12-08 修复「网费页面结构异常」：上游流量表的「套餐详情」列**内嵌了一张子表**，
   * 子表的 `<td data-col-seq>` 编号会与外层产品行撞号（如都含 1、2、3…）。
   * 正则 `/<td…>[\s\S]*?<\/td>/g` 非贪婪，外层 td 的内容会把子表整段吞进去，
   * 再用 `cells.set` 后写覆盖先写 → 产品名/流量列取到子表单元格 → `amountOf` 解析失败。
   *
   * 上游 Rust 用 scraper DOM 的 `cell.parent() == row` 只取当前行的直接子 td；
   * 这里用正则无法判父子，改用**同 seq 只保留首次出现**：外层产品行的 td 总在子表之前，
   * 首次命中的就是正确值，子表的撞号 td 一律忽略。
   */
  private static rowCells(row: string): Map<string, string> {
    // 用栈式 splitCells（只取当前行直接子 td、穿透嵌套子表），再统一转纯文本。
    // 原来这里用正则 + cells.has 去重，但正则会先被嵌套 td 截断，撞号去重救不回来。
    const raw: Map<string, string> = splitCells(row);
    const cells: Map<string, string> = new Map<string, string>();
    raw.forEach((html: string, seq: string) => {
      cells.set(seq, cellText(html));
    });
    return cells;
  }

  /* ------------------------------ 认证 ------------------------------ */

  private static async ensureActivated(): Promise<void> {
    if (LocalCampusService.activated) {
      return;
    }
    let current: string = NETWORK_LOGIN;
    let currentLogical: string = NETWORK_LOGIN;
    for (let hop = 0; hop < MAX_HOPS; hop++) {
      const response: UpstreamResponse = await UpstreamClient.get(current, false);
      if (response.isRedirect()) {
        const next: string = resolveLocation(response.url, response.location);
        const nextLogical: string = await LocalWebVpn.fromWebVpnUrl(next);
        /**
         * ⚠️ **不能「下一跳出现 sso 就判失效」**。
         *
         * 统一认证**有**会话时的正常签发路径就是：
         * `zfw…/sso/cas/index` → 302 `sso.buaa.edu.cn/login?service=…` →
         * 302 回 `zfw…/callback?ticket=ST-…` → 302 `zfw…/pay/card`。
         * 中间那跳**必然**落在 sso 域名上，看到它就抛错等于「只要需要签发就报登录失效」——
         * 表现为登录后第一次打开网费必失败（财务页不受影响，因为它用的是双重判据）。
         *
         * 真正的判据：**当前页和下一跳都停在 sso**（回不到业务站）才算会话没了。
         * 与 `LocalFinanceService.walkPortal` 保持一致。
         */
        if (isSso(nextLogical) && isSso(currentLogical)) {
          throw new ApiError(401, 'invalid_token',
            '统一身份认证会话已失效，请重新登录后再试');
        }
        current = next;
        currentLogical = nextLogical;
        continue;
      }
      if (response.status === 401 || response.status === 403) {
        throw new ApiError(401, 'invalid_token', '网费服务会话未建立，请重新登录后再试');
      }
      if (response.isOk()) {
        const finalLogical: string = await LocalWebVpn.fromWebVpnUrl(response.url);
        if (isAt(finalLogical, 'zfw.buaa.edu.cn', '/pay/card')) {
          LocalCampusService.activated = true;
          return;
        }
        if (isSso(finalLogical)) {
          throw new ApiError(401, 'invalid_token',
            '统一身份认证会话已失效，请重新登录后再试');
        }
        throw new ApiError(401, 'invalid_token',
          '网费服务未就绪（终点异常：' + finalLogical + '），请重新登录后再试');
      }
      throw new ApiError(response.status, 'campus_error',
        '网费服务暂时不可用（HTTP ' + response.status + '），请稍后重试');
    }
    throw new ApiError(401, 'invalid_token', '网费服务登录跳转过多，请重新登录后再试');
  }
}
