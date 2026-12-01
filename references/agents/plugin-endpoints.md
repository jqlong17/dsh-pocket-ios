# 1.45 插件自有端点：三件必查（2026-11-30 一天踩全）

新增/修改 `/dsh-pocket-ios/<endpoint>` 时，**三个坑必须同时确认**，缺一个就是静默失败：

1. **必须加进免 cookie 白名单**（`isLogin` 那串 `|| rawPath === ...`）。
   漏了它 → 请求在 DSH 层就被 401，插件的设备令牌校验根本没机会执行。
   实测：`identity` 漏加，App 的实例核对与地址自愈全部失效，**没有任何日志**。
2. **参数优先走 query**，body 只作兜底。
   宿主（DSH web）会先消费请求体，插件再 `readBody` 得到空串 →
   `JSON.parse('')` 抛 `Unexpected end of JSON input`。
   实测：`dir.list` 因此让「选择文件夹」第一屏永远「读取目录失败」。
3. **日志要落盘**：`recordDiagnostic` 只进内存缓冲区，排查时等于没有；
   永久线索一律用 `DiagFileLog.log`。

自测方式（别等真机）：
```bash
TOK=$(python3 -c "import json,pathlib;print(next(iter(json.loads((pathlib.Path.home()/'.dsh/dsh-pocket-ios/devices.json').read_text()).keys())))")
curl -sS -X POST "http://127.0.0.1:<插件端口>/dsh-pocket-ios/<endpoint>?path=~" \
  -H 'content-type: application/json' -H "x-dsh-pocket-device: $TOK" -d '{}'
```

