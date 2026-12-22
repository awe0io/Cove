// 等测试实例起来，注册第一个账号（自动成为管理员），把站点地址改成它自己的，
// 否则下载链接会指向默认的 localhost:5212（这台机器上是正式服）。
const origin = process.argv[2], api = origin + "/api/v4";
const account = { email: "dev@example.com", password: "cove-dev-pass-1" };
if (new URL(origin).port === "5212") throw new Error("拒绝对正式服端口操作");
const call = async (method, path, body, token) => {
  const r = await fetch(api + path, { method, headers: { "Content-Type": "application/json", ...(token && { Authorization: "Bearer " + token }) }, body: body && JSON.stringify(body) });
  const j = await r.json();
  if (j.code !== 0) throw new Error(`${method} ${path}: ${j.code} ${j.msg}`);
  return j.data;
};
let version;
for (let i = 0; i < 40 && !version; i++) version = await call("GET", "/site/ping").catch(() => new Promise((r) => setTimeout(r, 500)));
if (!version) throw new Error("测试实例没起来，看 .dev-server/run/<端口>/server.log");
await call("POST", "/user", { ...account, language: "zh-CN" });
const { token } = await call("POST", "/session/token", account);
await call("PATCH", "/admin/settings", { settings: { siteURL: origin } }, token.access_token);
console.log(`Cloudreve ${version}：${origin}，账号 ${account.email} / ${account.password}`);
