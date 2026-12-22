const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { createRuntime } = require("./runtime.cjs");

function loadView(runtime) {
  runtime.run(fs.readFileSync(path.join(__dirname, "..", "js", "view.js"), "utf8"));
}

test("流水展示排序：日期倒序、当天时间从晚到早、同一时间保持记账顺序、无时间排当天最后", () => {
  const runtime = createRuntime();
  loadView(runtime);
  runtime.run(`
    globalThis.recs = [
      { id: 1, date: "2026-12-20", time: "23:10", note: "深夜" },
      { id: 2, date: "2026-12-20", time: "08:05", note: "早上" },
      { id: 3, date: "2026-12-20", time: "12:00", note: "先记的午饭" },
      { id: 4, date: "2026-12-20", time: "", note: "无时间" },
      { id: 5, date: "2026-12-20", time: "12:00", note: "后记的午饭" },
      { id: 6, date: "2026-12-20", time: "00:00", note: "零点" },
      { id: 7, date: "2026-12-21", time: "", note: "新一天无时间" },
      { id: 8, date: "2026-12-19", time: "07:00", note: "前一天" },
      { id: 9, date: "2026-12-20", time: "25:00", note: "非法时间" }
    ];
  `);
  const order = runtime.run("recs.slice().sort(compareRecordsForDisplay).map(r => r.note).join(',')");
  assert.equal(order, "新一天无时间,深夜,后记的午饭,先记的午饭,早上,零点,非法时间,无时间,前一天");
  // 排序不改原数组
  assert.equal(runtime.run("recs[0].note"), "深夜");
});

test("首页最近流水与流水页共用同一排序，且不修改原记录数组顺序", () => {
  const runtime = createRuntime();
  loadView(runtime);
  runtime.run(`
    dataState.records = [
      { id: 1, date: "2026-12-20", time: "23:10", note: "深夜" },
      { id: 2, date: "2026-12-20", time: "08:05", note: "早上" },
      { id: 3, date: "2026-12-20", time: "12:00", note: "中午" },
      { id: 4, date: "2026-12-21", time: "09:00", note: "次日" },
      { id: 5, date: "2026-12-20", time: "", note: "无时间" },
      { id: 6, date: "2026-12-20", time: "01:30", note: "凌晨" }
    ];
  `);
  const before = runtime.run("JSON.stringify(dataState.records.map(r => r.id))");
  assert.equal(runtime.run("homeRecentRecords().map(r => r.note).join(',')"), "次日,深夜,中午,早上,凌晨");
  assert.equal(runtime.run("JSON.stringify(dataState.records.map(r => r.id))"), before);
});

test("流水明细渲染顺序：同一天按时间降序（最晚在上），无时间排最后", () => {
  const runtime = createRuntime();
  runtime.run(`
    const nodes = {};
    function node() {
      return { style: {}, children: [], hidden: false, appendChild(child) { this.children.push(child); },
        querySelectorAll() { return []; }, set innerHTML(value) { this.html = value; this.children = []; },
        get innerHTML() { return this.html || ""; } };
    }
    globalThis.document = {
      getElementById(id) { return nodes[id] || (nodes[id] = node()); },
      createElement() { return node(); }
    };
    window.scrollY = 0;
    window.scrollTo = () => {};
    filterState.periodMode = "all";
    uiState.activeTab = "detail";
    uiState.detailExpanded = true;
    dataState.accounts = [{ id: 1, name: "微信" }];
    dataState.records = [
      { id: 1, type: "支出", category: "餐饮", account: 1, amountCents: 100, date: "2026-12-20", time: "23:10", note: "深夜" },
      { id: 2, type: "支出", category: "餐饮", account: 1, amountCents: 100, date: "2026-12-20", time: "08:05", note: "早上" },
      { id: 3, type: "支出", category: "餐饮", account: 1, amountCents: 100, date: "2026-12-20", time: "12:00", note: "中午" },
      { id: 4, type: "支出", category: "餐饮", account: 1, amountCents: 100, date: "2026-12-20", time: "", note: "无时间" },
      { id: 5, type: "支出", category: "餐饮", account: 1, amountCents: 100, date: "2026-12-21", time: "", note: "次日" }
    ];
    globalThis.nodes = nodes;
  `);
  loadView(runtime);
  runtime.run("renderList()");
  const order = runtime.run(`nodes.list.children.filter(x => x.className.split(" ").includes("row")).map(row => {
    const match = /row-note">([^<]*)</.exec(row.innerHTML);
    return match ? match[1] : "";
  }).join(",")`);
  assert.equal(order, "次日,深夜,中午,早上,无时间");
  // 每日合计不受当天顺序影响
  assert.match(runtime.run('nodes.detailPeriodTotals.innerHTML'), /共 5 笔/);
  assert.equal(runtime.run('nodes.list.children.filter(x => x.className === "date-head").length'), 2);
});
