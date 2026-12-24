window.__ModuleLoader__.load({
  id: "dsh-pocket-ios",
  factory: (require) => {
    var module = { exports: {} };
    var exports = module.exports;
    var React = require("react");

    var APP_STORE_URL = "https://apps.apple.com/app/id6832288744";
    var REPO_URL = "https://github.com/jqlong17/dsh-pocket-ios";
    var DOC_URL = "https://dsh-pocket.pobbot.com/docs";
    var KOFI_URL = "https://ko-fi.com/pobbot";
    var QR_SVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100%\" height=\"100%\" viewBox=\"0 0 37 37\" shape-rendering=\"crispEdges\"><path fill=\"#ffffff\" d=\"M0 0h37v37H0z\"/><path stroke=\"#000000\" d=\"M4 4.5h7m3 0h1m4 0h5m2 0h7M4 5.5h1m5 0h1m2 0h1m7 0h1m2 0h1m1 0h1m5 0h1M4 6.5h1m1 0h3m1 0h1m1 0h1m5 0h1m1 0h1m3 0h1m1 0h1m1 0h3m1 0h1M4 7.5h1m1 0h3m1 0h1m1 0h2m7 0h1m1 0h1m2 0h1m1 0h3m1 0h1M4 8.5h1m1 0h3m1 0h1m1 0h8m2 0h3m1 0h1m1 0h3m1 0h1M4 9.5h1m5 0h1m1 0h2m1 0h5m2 0h1m1 0h1m1 0h1m5 0h1M4 10.5h7m1 0h1m1 0h1m1 0h1m1 0h1m1 0h1m1 0h1m1 0h1m1 0h7M12 11.5h1m1 0h1m1 0h2m1 0h2m2 0h2M4 12.5h1m1 0h5m5 0h1m1 0h2m1 0h1m1 0h1m2 0h5M8 13.5h1m5 0h2m7 0h4m1 0h1m3 0h1M5 14.5h1m3 0h2m1 0h1m1 0h3m5 0h1m1 0h1m1 0h2M4 15.5h5m6 0h2m1 0h1m1 0h1m1 0h2m1 0h2m1 0h2m1 0h1M5 16.5h3m1 0h2m1 0h2m5 0h3m5 0h1m1 0h2M4 17.5h4m3 0h3m1 0h1m1 0h2m4 0h6m3 0h1M8 18.5h3m3 0h1m2 0h4m1 0h1m2 0h1m2 0h3M5 19.5h2m2 0h1m1 0h1m3 0h1m1 0h1m1 0h1m2 0h3m3 0h1m2 0h1M4 20.5h2m2 0h1m1 0h6m2 0h1m1 0h4m3 0h1m1 0h2M4 21.5h6m1 0h1m1 0h3m5 0h3m2 0h3m1 0h1m1 0h1M4 22.5h1m4 0h3m2 0h2m3 0h3m2 0h2m2 0h1m1 0h1M4 23.5h1m2 0h3m3 0h1m1 0h2m1 0h1m5 0h2m2 0h1m2 0h1M4 24.5h1m1 0h3m1 0h1m3 0h3m4 0h1m2 0h5m1 0h3M12 25.5h3m1 0h3m2 0h2m1 0h1m3 0h5M4 26.5h7m6 0h2m3 0h3m1 0h1m1 0h3M4 27.5h1m5 0h1m1 0h6m5 0h2m3 0h1M4 28.5h1m1 0h3m1 0h1m1 0h5m1 0h1m2 0h1m2 0h5m1 0h1m1 0h1M4 29.5h1m1 0h3m1 0h1m1 0h2m8 0h1m4 0h1m1 0h2M4 30.5h1m1 0h3m1 0h1m1 0h1m1 0h1m3 0h2m3 0h2m1 0h6M4 31.5h1m5 0h1m3 0h2m3 0h1m2 0h1m1 0h2m1 0h3m1 0h1M4 32.5h7m1 0h2m1 0h1m1 0h4m1 0h2m1 0h1m2 0h1m1 0h1\"/></svg>";


    // 跟随 DSH 设置页的语言：locale 服务会同步 <html lang>，这里监听变化。
    function currentLang() {
      try {
        var tag = (document.documentElement.lang || navigator.language || "zh").toLowerCase();
        return tag.indexOf("zh") === 0 ? "zh" : "en";
      } catch (e) { return "zh"; }
    }
    function useLang() {
      var state = React.useState(currentLang());
      React.useEffect(function () {
        if (typeof MutationObserver === "undefined") return undefined;
        var observer = new MutationObserver(function () { state[1](currentLang()); });
        observer.observe(document.documentElement, { attributes: true, attributeFilter: ["lang"] });
        return function () { observer.disconnect(); };
      }, []);
      return state[0];
    }
    function makeT(lang) { return function (zh, en) { return lang === "zh" ? zh : en; }; }

    function makeChipStyles(theme) {
      var base = {
        display: "inline-flex", alignItems: "center", padding: "3px 9px", borderRadius: 999,
        fontSize: 12, fontWeight: 500, color: theme.brandText,
        background: theme.brandSoftBg, border: "1px solid " + theme.brandSoftBorder, cursor: "pointer"
      };
      var primary = Object.assign({}, base, {
        color: "#ffffff", background: theme.brand, border: "1px solid " + theme.brand
      });
      return { chipStyle: base, chipPrimary: primary };
    }

    function copyText(text) {
      try { if (navigator.clipboard && window.isSecureContext) { navigator.clipboard.writeText(text); return true; } } catch (e) {}
      try {
        var area = document.createElement("textarea");
        area.value = text; area.style.position = "fixed"; area.style.top = "-1000px"; area.style.opacity = "0";
        document.body.appendChild(area); area.focus(); area.select();
        var ok = document.execCommand("copy");
        document.body.removeChild(area);
        return ok;
      } catch (e) { return false; }
    }

    function unwrapRpc(result) {
      if (result && typeof result === "object" && "ok" in result) {
        if (!result.ok) return Promise.reject(new Error((result.error && result.error.message) || makeT(currentLang())("RPC 失败", "RPC failed")));
        return result.value !== undefined ? result.value : result;
      }
      if (result && typeof result === "object" && result.result) return unwrapRpc(result.result);
      return result;
    }

    // ===== 单个连接卡片：配对二维码 + 地址 + 密码管理 =====
    function AccessPanelCard(props) {
      var theme = props.theme || getTheme(false);
      var chips = makeChipStyles(theme);
      var chipStyle = chips.chipStyle;
      var chipPrimary = chips.chipPrimary;
      var pairState = React.useState({ loading: true, error: null, data: null });
      var pairValue = pairState[0];
      var setPair = pairState[1];
      var remainingState = React.useState(300);
      var remaining = remainingState[0];
      var setRemaining = remainingState[1];
      var statusState = React.useState(null);
      var status = statusState[0];
      var setStatus = statusState[1];
      var loadingState = React.useState(true);
      var loading = loadingState[0];
      var setLoading = loadingState[1];

      // 本模式真正可用的地址。
      //
      // 不能用 `status.address || status.httpsUrl`：`httpsUrl` 永远是 **Tailscale** 的
      // 固定域名，而 Cloudflare / 局域网 / EasyTier 模式下 address 可能暂时为空（隧道启动中），
      // 那样面板会把 tailscale 域名显示在「Cloudflare」下面 —— 用户看到的就是
      // 「选了 Cloudflare，地址却是 *.ts.net」（2026-11-24 反馈）。
        // 这两个 ref 必须在 addressForMode 之前声明：addressForMode 会读 pairBaseRef，
        // var 虽提升但值为 undefined，放在后面会 TypeError 导致整个面板白屏（2026-11-25 实测）。
        var pairBaseRef = React.useRef(null);
        var pairRetryRef = React.useRef(0);
        var pairRetryTimer = React.useRef(null);
        var addressForMode = status
          ? (status.address
             || (status.mode === "tailscale" ? status.httpsUrl : null)
             // 二维码已经给出地址、但状态还没 ready（隧道刚建好）：显示二维码用的那个，
             // 避免出现「显示正在启动，其实扫码能进」的矛盾（2026-11-25 实测）。
             || pairBaseRef.current
             || null)
          : null;
      var showPinState = React.useState(false);
      var showPin = showPinState[0];
      var setShowPin = showPinState[1];
      var copiedState = React.useState(null);
      var copied = copiedState[0];
      var setCopied = copiedState[1];
      var editingState = React.useState(false);
      var editing = editingState[0];
      var setEditing = editingState[1];
      var customState = React.useState("");
      var customPin = customState[0];
      var setCustomPin = customState[1];
      var busyState = React.useState(false);
      var busy = busyState[0];
      var setBusy = busyState[1];
      var pollRef = React.useRef(null);
      var errorState = React.useState(null);
      var actionError = errorState[0];
      var setActionError = errorState[1];
      // 插件自身更新提示（只提示，不自动安装）
      var updateState = React.useState(null);
      var updateInfo = updateState[0];
      var setUpdateInfo = updateState[1];

      var setMode = function (mode) {
        if (!props.rpcCall) return;
        setBusy(true); setActionError(null);
        Promise.resolve(props.rpcCall("mode.set", { mode: mode })).then(unwrapRpc).then(function (st) {
          // mode.set 返回的是轻量状态（address 为 null，避免切到 Cloudflare 时被
          // 下载/注册拖到超时）。直接拿它渲染会显示「当前方式还没有地址」，
          // 所以立刻再拉一次完整状态。
          setStatus(st || null); setBusy(false);
          // 切了连接方式，旧二维码必然失效：先清掉，避免用户扫到上一张（地址可能一模一样）
          setPair({ loading: true, error: null, data: null });
          if (typeof fastPoll === "function") fastPoll();
          refreshStatus();
          // 切了模式，二维码必须重新生成（Cloudflare / 局域网的地址都不同）
          generatePair();
        }).catch(function (e) {
          setBusy(false); setActionError(String((e && e.message) || e));
          // 请求超时不代表没切成功：服务端可能已经保存了模式（Tailscale 的 serve 很慢）。
          // 刷新一次状态，至少让单选按钮和地址跟上真实值。
          refreshStatus();
        });
      };

      React.useEffect(function () {
        if (!props.rpcCall) return;
        Promise.resolve(props.rpcCall("update.status", {}))
          .then(unwrapRpc)
          .then(function (value) { setUpdateInfo(value || null); })
          .catch(function () { /* 查不到就不提示 */ });
      }, []);

      var refreshStatus = function () {
        if (!props.rpcCall) { setLoading(false); return; }
        Promise.resolve(props.rpcCall("tailscale.status", {})).then(unwrapRpc).then(function (s) {
          setStatus(s || null); setLoading(false);
          // 一旦就绪就停轮询，并补生成二维码（地址此刻才有效）
          if (s && s.state === "ready") {
            if (pollRef.current) { clearInterval(pollRef.current); pollRef.current = null; }
            if (s.mode === "cloudflare") generatePair();
          }
        }).catch(function () { setLoading(false); });
      };

        // 切换模式后先密集刷新几次：mode.set 已带完整状态，但地址/二维码可能还在变，
        // 2 秒一次的轮询会让人觉得「切完要等两秒」（2026-11-25 反馈）。
        var fastPoll = function () {
          var n = 0;
          var t = setInterval(function () {
            refreshStatus();
            n += 1;
            if (n >= 4) { clearInterval(t); }
          }, 700);
        };

      var generatePair = function () {
        if (!props.rpcCall) return;
        Promise.resolve(props.rpcCall("pair.create", {})).then(unwrapRpc).then(function (data) {
          var pairUrl = String((data && data.url) || "");
          pairBaseRef.current = pairUrl ? pairUrl.split("?")[0] : null;
          // 插件侧不阻塞 RPC：隧道没就绪时回 { retry: true }，这里自己重试。
          if (data && data.retry) {
            setPair({ loading: true, error: null, data: null });
            if (pairRetryTimer.current) { clearTimeout(pairRetryTimer.current); }
            pairRetryTimer.current = setTimeout(function () { generatePair(); }, 2000);
            return;
          }
          setPair({ loading: false, error: null, data: data });
            pairRetryRef.current = 0;
          setRemaining(data && data.expiresIn ? data.expiresIn : 300);
        }).catch(function (e) {
          var msg = String((e && e.message) || e);
          // Cloudflare 隧道刚建好时地址还没生效：不当失败，自动重试几次。
          if (msg.indexOf("等它生效") >= 0 || msg.indexOf("隧道还在启动") >= 0) {
            var tries = (pairRetryRef.current || 0) + 1;
            pairRetryRef.current = tries;
            setPair({ loading: true, error: null, data: null });
            if (tries <= 10) {
              if (pairRetryTimer.current) { clearTimeout(pairRetryTimer.current); }
              pairRetryTimer.current = setTimeout(function () { generatePair(); }, 3000);
              return;
            }
            msg = makeT(currentLang())("隧道一直没生效，请检查网络后重新切换连接方式。", "The tunnel never became reachable — check your network and switch modes again.");
          }
          pairRetryRef.current = 0;
          if (msg.indexOf("unknown endpoint") >= 0) msg = makeT(currentLang())("配对服务未就绪：请重启 DSH 后再刷新本页。", "Pairing service not ready: restart DSH and refresh this page.");
          setPair({ loading: false, error: msg, data: null });
        });
      };

      React.useEffect(function () {
        refreshStatus();
        generatePair();
        // 倒计时到末期自动换新码（用户要的就是持续刷新，接受"扫到刚换掉"的概率）。
        // 10 分钟有效期（PAIR_TTL_MS），剩 30 秒换——比原来的 60 秒/剩 8 秒宽松得多。
        var timer = setInterval(function () {
          setRemaining(function (prev) {
            var next = prev - 1;
            if (next <= 30) { generatePair(); return 300; }
            return next;
          });
        }, 1000);
        // 隧道/下载还没就绪时轮询：Cloudflare 首次要下 24MB，不能让用户干等白屏。
        // 状态从 starting 变 ready 后，再补生成一次二维码（此时的地址才是隧道地址）。
        var poll = setInterval(function () {
          refreshStatus();
        }, 2000);

        pollRef.current = poll;
        return function () { clearInterval(timer); if (pollRef.current) clearInterval(pollRef.current); };
      }, []);

      var mask = new Array(status && status.pin ? status.pin.length : 8).fill("•").join("");
      var copy = function (text, field) {
        if (!text) return;
        copyText(text); setCopied(field);
        setTimeout(function () { setCopied(null); }, 1500);
      };
      var savePin = function (nextPin) {
        if (!props.rpcCall) return;
        if (!/^[A-Za-z0-9]{8,64}$/.test(nextPin)) { setActionError(makeT(currentLang())("密码需为 8-64 位英文字母或数字", "PIN must be 8–64 letters or digits")); return; }
        setBusy(true); setActionError(null);
        Promise.resolve(props.rpcCall("pin.set", { pin: nextPin })).then(unwrapRpc).then(function (s) {
          setStatus(s || status); setShowPin(true); setEditing(false); setCustomPin(""); setBusy(false);
        }).catch(function (e) { setBusy(false); setActionError(String((e && e.message) || e)); });
      };
      var refreshPin = function () {
        if (!props.rpcCall) return;
        setBusy(true); setActionError(null);
        Promise.resolve(props.rpcCall("pin.refresh", {})).then(unwrapRpc).then(function (s) {
          setStatus(s || status); setShowPin(true); setBusy(false);
        }).catch(function (e) { setBusy(false); setActionError(String((e && e.message) || e)); });
      };

      var modes = (status && status.modes) || [
        { id: "relay", label: "Pocket 中继 (E2EE)" },
        { id: "lan", label: "局域网" },
        { id: "tailscale", label: "Tailscale" },
        { id: "cloudflare", label: "Cloudflare" },
        { id: "easytier", label: "EasyTier" }
      ];
      React.useEffect(function () {
        var ver = (status && status.version) || (updateInfo && updateInfo.current) || null;
        if (ver && typeof props.onVersion === "function") props.onVersion(ver);
      }, [status && status.version, updateInfo && updateInfo.current]);
      React.useEffect(function () {
        if (typeof props.onStatusChange === "function" && status) {
          props.onStatusChange((status.mode || "") + ":" + (status.state || "") + ":" + (status.address || ""));
        }
      }, [status && status.mode, status && status.state, status && status.address]);
      var activeMode = (status && status.mode) || "relay";
      var modeHint = activeMode === "relay"
        ? makeT(currentLang())("端到端加密（AES-256-GCM），跨网免 VPN，不冲突代理。默认使用 wss://relay.pobbot.com，也支持填写自建中继地址。", "End-to-end encrypted (AES-256-GCM), works across networks without VPN. Defaults to wss://relay.pobbot.com or your self-hosted relay.")
        : activeMode === "lan"
        ? makeT(currentLang())("手机和电脑连同一个 Wi-Fi 时用这个：不经过任何服务器，速度最快也最稳。换到别的网络就连不上了。", "Use this when phone and computer share a Wi-Fi: no server involved, fastest and most stable. Won't work from other networks.")
        : activeMode === "cloudflare"
        ? makeT(currentLang())("手机不用装任何东西，扫码直接连。适合局域网/临时使用。首次会自动下载约 20MB 的 cloudflared。", "Nothing to install on the phone — just scan. Best for LAN or temporary use. First run auto-downloads cloudflared (~20MB).")
        : activeMode === "easytier"
          ? makeT(currentLang())("高级选项：电脑跑 EasyTier 组网，在手机代理 App（如 Shadowrocket）加载下方订阅配置（「配置」模式，勿开全局代理）。", "Advanced: EasyTier on the computer; load the subscription below in your phone proxy app (e.g. Shadowrocket) in Config mode.")
          : makeT(currentLang())("手机和电脑都要装 Tailscale：App Store（海外区）可下载，免费；两端登录同一个账号即可。适合长期、多设备使用。", "Install Tailscale on both ends — free from an overseas App Store; sign in with the same account. Best for long-term, multi-device use.");

        // —— Cloudflare 地址类型：临时地址（quick） / 固定域名（named）——
        var namedSyncedRef = React.useRef(false);
        var namedState = React.useState((status && status.cloudflare && status.cloudflare.mode) === "named");
        var namedOn = namedState[0]; var setNamedOn = namedState[1];
        var advNamedState = React.useState(false);
        var showAdvNamed = advNamedState[0]; var setShowAdvNamed = advNamedState[1];
        var namedFields = React.useState({
          hostname: (status && status.cloudflare && status.cloudflare.hostname) || "",
          token: (status && status.cloudflare && status.cloudflare.token) || "",
          external: Boolean(status && status.cloudflare && status.cloudflare.external),
          tunnelId: (status && status.cloudflare && status.cloudflare.tunnelId) || "",
          credentialsFile: (status && status.cloudflare && status.cloudflare.credentialsFile) || ""
        });
        var namedValues = namedFields[0]; var setNamedValues = namedFields[1];
        var namedMsgState = React.useState(null);
        var namedMsg = namedMsgState[0]; var setNamedMsg = namedMsgState[1];

        React.useEffect(function () {
          if (namedSyncedRef.current || !status || !status.cloudflare) return;
          namedSyncedRef.current = true;
          var cf = status.cloudflare;
          setNamedOn(cf.mode === "named");
          setNamedValues({
            hostname: cf.hostname || "",
            token: cf.token || "",
            external: Boolean(cf.external),
            tunnelId: cf.tunnelId || "",
            credentialsFile: cf.credentialsFile || ""
          });
          if (!cf.token && (cf.tunnelId || cf.credentialsFile)) setShowAdvNamed(true);
        }, [status && status.cloudflare]);

        var fieldInput = function (key, placeholder, type) {
          return React.createElement("input", {
            key: key,
            type: type || "text",
            placeholder: placeholder,
            value: namedValues[key] || "",
            onChange: function (e) {
              var patch = {}; patch[key] = e.target.value;
              setNamedValues(Object.assign({}, namedValues, patch));
            },
            style: { padding: "7px 9px", borderRadius: 8, border: "1px solid " + theme.inputBorder, fontSize: 12, background: theme.inputBg, color: theme.text, width: "100%", boxSizing: "border-box" }
          });
        };

        var saveNamed = function (turnOn) {
          if (!props.rpcCall) return;
          setBusy(true); setNamedMsg(null);
          var payload = turnOn
            ? {
                mode: "named",
                hostname: namedValues.hostname,
                token: namedValues.token,
                external: Boolean(namedValues.external),
                tunnelId: namedValues.tunnelId,
                credentialsFile: namedValues.credentialsFile
              }
            : {
                mode: "quick",
                hostname: namedValues.hostname,
                token: namedValues.token,
                external: Boolean(namedValues.external),
                tunnelId: namedValues.tunnelId,
                credentialsFile: namedValues.credentialsFile
              };
          Promise.resolve(props.rpcCall("cloudflare.config", payload)).then(unwrapRpc).then(function (st) {
            setBusy(false); setStatus(st || null);
            setNamedMsg({ ok: true, text: turnOn ? makeT(currentLang())("已保存并切换为固定域名", "Saved — fixed domain enabled") : makeT(currentLang())("已切换为临时地址", "Switched to temporary URL") });
            setPair({ loading: true, error: null, data: null });
            if (typeof fastPoll === "function") fastPoll();
            refreshStatus();
            generatePair();
          }).catch(function (e) {
            setBusy(false);
            setNamedMsg({ ok: false, text: String((e && e.message) || e) });
          });
        };

        var namedBlock = null;
        if (activeMode === "cloudflare") {
          var localTargetPort = (status && status.port) || 3091;
          var namedChildren = [
            React.createElement("div", { key: "seg", style: { display: "flex", gap: 8, alignItems: "center", flexWrap: "wrap", fontSize: 12 } },
              React.createElement("span", { style: { opacity: 0.7 } }, makeT(currentLang())("地址类型：", "Tunnel type:")),
              React.createElement("button", {
                key: "quick",
                type: "button",
                onClick: function () { setNamedOn(false); setNamedMsg(null); saveNamed(false); },
                disabled: busy,
                style: { padding: "4px 10px", borderRadius: 999, fontSize: 12, cursor: "pointer",
                  border: "1px solid " + (namedOn ? theme.btnBorder : theme.brand),
                  color: namedOn ? theme.text : theme.brandText,
                  background: namedOn ? theme.btnBg : theme.brandActiveBg,
                  fontWeight: namedOn ? 400 : 600 }
              }, makeT(currentLang())("临时地址（零配置）", "Temporary (zero config)")),
              React.createElement("button", {
                key: "named",
                type: "button",
                onClick: function () { setNamedOn(true); setNamedMsg(null); },
                disabled: busy,
                style: { padding: "4px 10px", borderRadius: 999, fontSize: 12, cursor: "pointer",
                  border: "1px solid " + (namedOn ? theme.brand : theme.btnBorder),
                  color: namedOn ? theme.brandText : theme.text,
                  background: namedOn ? theme.brandActiveBg : theme.btnBg,
                  fontWeight: namedOn ? 600 : 400 }
              }, makeT(currentLang())("固定域名（重启不变）", "Fixed domain (permanent)")))
          ];
          if (namedOn) {
            var formItems = [
              fieldInput("hostname", makeT(currentLang())("固定域名，例如 dsh.example.com", "Hostname, e.g. dsh.example.com")),
              !namedValues.external
                ? fieldInput("token", makeT(currentLang())("Cloudflare Tunnel Token（eyJ...，推荐）", "Cloudflare Tunnel Token (eyJ..., recommended)"), "password")
                : null,
              React.createElement("label", {
                key: "ext",
                style: { display: "flex", alignItems: "center", gap: 6, fontSize: 11.5, opacity: 0.78, cursor: "pointer", marginTop: 2 }
              },
                React.createElement("input", {
                  type: "checkbox",
                  checked: Boolean(namedValues.external),
                  onChange: function (e) { setNamedValues(Object.assign({}, namedValues, { external: e.target.checked })); },
                  style: { accentColor: theme.brand, margin: 0 }
                }),
                makeT(currentLang())("我已在本机自行运行 cloudflared（只需填固定域名）", "I already run cloudflared externally (hostname only)")),
              !namedValues.external
                ? React.createElement("div", { key: "adv-toggle" },
                    React.createElement("button", {
                      type: "button",
                      onClick: function () { setShowAdvNamed(!showAdvNamed); },
                      style: { background: "none", border: "none", padding: 0, fontSize: 11, color: theme.brandText, cursor: "pointer", opacity: 0.9 }
                    }, React.createElement("span", { style: { display: "inline-flex", alignItems: "center", gap: 4 } },
                      React.createElement("svg", { width: 12, height: 12, viewBox: "0 0 12 12", fill: "none", stroke: "currentColor", strokeWidth: 1.5, strokeLinecap: "round", strokeLinejoin: "round", style: { transform: showAdvNamed ? "rotate(0deg)" : "rotate(-90deg)", transition: "transform 0.15s" } },
                        React.createElement("path", { d: "M3 4.5L6 7.5L9 4.5" })),
                      makeT(currentLang())("高级：使用本地 Tunnel ID + 凭证文件", "Advanced: local Tunnel ID + credentials file"))))
                : null,
              (!namedValues.external && showAdvNamed)
                ? React.createElement("div", { key: "adv-fields", style: { display: "grid", gap: 6 } },
                    fieldInput("tunnelId", makeT(currentLang())("Tunnel ID（可选，填 Token 时留空）", "Tunnel ID (leave blank when using Token)")),
                    fieldInput("credentialsFile", makeT(currentLang())("本地凭证/配置文件路径，如 /Users/you/.cloudflared/config.yml", "Local config/credentials path")))
                : null,
              React.createElement("div", { key: "actions", style: { display: "flex", alignItems: "center", gap: 8, marginTop: 2 } },
                React.createElement("button", {
                  key: "save",
                  type: "button",
                  onClick: function () { saveNamed(true); },
                  disabled: busy,
                  style: chipPrimary
                }, makeT(currentLang())("保存并启用", "Save & enable")),
                namedMsg ? React.createElement("span", {
                  key: "msg",
                  style: { fontSize: 11.5, color: namedMsg.ok ? theme.successText : theme.errorText }
                }, namedMsg.text) : null),
              React.createElement("div", { key: "hint", style: { fontSize: 11, opacity: 0.68, lineHeight: 1.55 } },
                makeT(currentLang())(
                  "配置步骤：在 Cloudflare Zero Trust → Networks → Tunnels 创建隧道，将 Public Hostname 指向 http://127.0.0.1:" + localTargetPort + "，复制 Tunnel Token 填在上方保存即可；重启不变且无 429 限流。",
                  "Setup: in Cloudflare Zero Trust → Networks → Tunnels, create a tunnel pointing Public Hostname to http://127.0.0.1:" + localTargetPort + ", paste the Tunnel Token above and save. Permanent URL, no 429 rate limits."))
            ];
            namedChildren.push(React.createElement("div", { key: "form", style: { marginTop: 8, display: "grid", gap: 6 } }, ...formItems));
          } else if (namedMsg) {
            namedChildren.push(React.createElement("div", {
              key: "qmsg",
              style: { marginTop: 6, fontSize: 11.5, color: namedMsg.ok ? theme.successText : theme.errorText }
            }, namedMsg.text));
          }
          namedBlock = React.createElement("div", { style: { marginBottom: 10, padding: "9px 11px", borderRadius: 10, background: theme.subtleBg, border: "1px solid " + theme.subtleBorder } }, ...namedChildren);
        }

        // —— Pocket 中继 (E2EE) 配置 ——
        var relayUrlState = React.useState((status && status.relay && status.relay.relayUrl) || "wss://relay.pobbot.com");
        var relayUrlInput = relayUrlState[0]; var setRelayUrlInput = relayUrlState[1];
        var relaySyncedRef = React.useRef(false);
        var relayMsgState = React.useState(null);
        var relayMsg = relayMsgState[0]; var setRelayMsg = relayMsgState[1];
        React.useEffect(function () {
          if (relaySyncedRef.current || !status || !status.relay || !status.relay.relayUrl) return;
          relaySyncedRef.current = true;
          setRelayUrlInput(status.relay.relayUrl);
        }, [status && status.relay && status.relay.relayUrl]);

        var saveRelayConfig = function (regenerate) {
          if (!props.rpcCall) return;
          setBusy(true); setRelayMsg(null);
          var payload = { relayUrl: relayUrlInput.trim() || "wss://relay.pobbot.com" };
          if (regenerate) payload.regenerate = true;
          Promise.resolve(props.rpcCall("relay.config", payload)).then(unwrapRpc).then(function (st) {
            setBusy(false); setStatus(st || status);
            setRelayMsg({ ok: true, text: regenerate
              ? makeT(currentLang())("已重新生成房间与 E2EE 密钥，请重新扫码", "Regenerated room & E2EE key — please scan again")
              : makeT(currentLang())("已保存中继地址", "Relay URL saved") });
            setPair({ loading: true, error: null, data: null });
            if (typeof fastPoll === "function") fastPoll();
            refreshStatus();
            generatePair();
          }).catch(function (e) {
            setBusy(false);
            setRelayMsg({ ok: false, text: String((e && e.message) || e) });
          });
        };

        var toggleRelayStandby = function (nextEnabled) {
          if (!props.rpcCall) return;
          setBusy(true); setRelayMsg(null);
          Promise.resolve(props.rpcCall("relay.config", { alwaysOn: Boolean(nextEnabled) })).then(unwrapRpc).then(function (st) {
            setBusy(false); setStatus(st || status);
            setRelayMsg({ ok: true, text: nextEnabled
              ? makeT(currentLang())("已开启后台中继保底，切换模式时中继不断开", "Relay standby enabled — stays online across mode switches")
              : makeT(currentLang())("已关闭后台中继保底（仅在选「中继」时运行）", "Relay standby disabled (runs only when Relay mode is selected)") });
            refreshStatus();
          }).catch(function (e) {
            setBusy(false);
            setRelayMsg({ ok: false, text: String((e && e.message) || e) });
          });
        };

        var relayInfo = (status && status.relay) || {};
        var relayAlwaysOn = (status && typeof status.relayAlwaysOn === "boolean")
          ? status.relayAlwaysOn
          : (typeof relayInfo.alwaysOn === "boolean" ? relayInfo.alwaysOn : true);
        var relayStateText = relayInfo.state === "connected"
          ? makeT(currentLang())("在线", "Online")
          : relayInfo.state === "error"
            ? makeT(currentLang())("重连中", "Reconnecting")
            : (!relayAlwaysOn && activeMode !== "relay")
              ? makeT(currentLang())("已关闭", "Off")
              : makeT(currentLang())("连接中…", "Connecting…");
        var relayDotColor = relayInfo.state === "connected"
          ? theme.dotOk
          : ((!relayAlwaysOn && activeMode !== "relay") ? theme.dotOff : theme.warnText);
        var relayStandbyBar = React.createElement("div", {
          style: {
            display: "flex", alignItems: "center", justifyContent: "space-between",
            gap: 8, flexWrap: "wrap", marginBottom: 10, padding: "7px 10px",
            borderRadius: 9, background: theme.subtleBg, border: "1px solid " + theme.subtleBorder, fontSize: 12
          }
        },
          React.createElement("div", { style: { display: "flex", alignItems: "center", gap: 7, flexWrap: "wrap" } },
            React.createElement("span", {
              style: { width: 8, height: 8, borderRadius: 4, background: relayDotColor, display: "inline-block" }
            }),
            React.createElement("span", { style: { fontWeight: 600 } },
              makeT(currentLang())("中继保底：", "Relay standby: ") + relayStateText),
            relayInfo.clientOnline
              ? React.createElement("span", { style: { fontSize: 11, color: theme.brandText, fontWeight: 600 } },
                  makeT(currentLang())("· 手机在线", "· Phone online"))
              : null,
            activeMode !== "relay" && relayAlwaysOn
              ? React.createElement("span", { style: { fontSize: 11, opacity: 0.65 } },
                  makeT(currentLang())("（与当前通道并行，无 VPN 时自动兜底）", "(runs alongside active route for VPN-free failover)"))
              : null),
          React.createElement("label", {
            style: { display: "inline-flex", alignItems: "center", gap: 5, cursor: busy ? "default" : "pointer", fontSize: 11.5, opacity: busy ? 0.55 : 0.9 }
          },
            React.createElement("input", {
              type: "checkbox",
              checked: relayAlwaysOn,
              disabled: busy,
              onChange: function (e) { toggleRelayStandby(e.target.checked); },
              style: { accentColor: theme.brand, margin: 0 }
            }),
            makeT(currentLang())("后台常开保底", "Always on")));

        var relayBlock = null;
        if (activeMode === "relay") {
          relayBlock = React.createElement("div", {
            style: { marginBottom: 10, padding: "9px 11px", borderRadius: 10, background: theme.subtleBg, border: "1px solid " + theme.subtleBorder }
          },
            React.createElement("div", { style: { display: "flex", gap: 8, alignItems: "center", flexWrap: "wrap", fontSize: 12, marginBottom: 6 } },
              React.createElement("span", { style: { fontWeight: 600 } }, makeT(currentLang())("中继服务器：", "Relay URL:")),
              relayInfo.roomId
                ? React.createElement("span", { style: { opacity: 0.65, fontSize: 11 } }, "Room: " + relayInfo.roomId)
                : null,
              relayInfo.clientOnline
                ? React.createElement("span", { style: { fontSize: 11, color: theme.brandText, fontWeight: 600 } }, makeT(currentLang())("手机在线", "Phone online"))
                : null),
            React.createElement("div", { style: { display: "flex", gap: 8, alignItems: "center", flexWrap: "wrap" } },
              React.createElement("input", {
                type: "text",
                placeholder: "wss://relay.pobbot.com",
                value: relayUrlInput,
                onChange: function (e) { setRelayUrlInput(e.target.value); },
                style: { padding: "7px 9px", borderRadius: 8, border: "1px solid " + theme.inputBorder, fontSize: 12, background: theme.inputBg, color: theme.text, flex: "1 1 220px", minWidth: 160, boxSizing: "border-box" }
              }),
              React.createElement("button", { type: "button", disabled: busy, onClick: function () { saveRelayConfig(false); }, style: chipPrimary },
                makeT(currentLang())("保存", "Save")),
              React.createElement("button", {
                type: "button", disabled: busy, onClick: function () { saveRelayConfig(true); },
                style: { padding: "5px 10px", borderRadius: 7, border: "1px solid " + theme.btnBorder, background: "transparent", color: theme.text, fontSize: 12, cursor: busy ? "default" : "pointer", opacity: 0.8, marginLeft: 4 }
              }, makeT(currentLang())("重新生成密钥", "Regenerate key"))),
            relayMsg
              ? React.createElement("div", { style: { marginTop: 6, fontSize: 11, color: relayMsg.ok ? theme.brandText : theme.warnText } }, relayMsg.text)
              : null);
        }

      return React.createElement("div", { style: { padding: 14, borderRadius: 12, border: "1px solid " + theme.cardBorder, background: theme.cardBg, color: theme.text } },
        React.createElement("div", { style: { fontWeight: 600, fontSize: 14, marginBottom: 8 } },
          makeT(currentLang())("连接方式", "Connection")),
        // 连接方式单选，二维码始终对应当前选中的方式
        React.createElement("div", { style: { display: "flex", gap: 16, alignItems: "center", flexWrap: "wrap", marginBottom: 6 } },
          modes.map(function (m) {
            var selected = m.id === activeMode;
            return React.createElement("label", {
              key: m.id,
              style: { display: "flex", alignItems: "center", gap: 6, cursor: busy ? "default" : "pointer", fontSize: 13, opacity: busy ? 0.5 : 1 }
            },
              React.createElement("input", {
                type: "radio", name: "pocket-conn-mode", checked: selected, disabled: busy,
                onChange: function () { if (!selected) setMode(m.id); },
                style: { accentColor: theme.brand, margin: 0 }
              }),
              React.createElement("span", { style: { fontWeight: selected ? 600 : 400 } }, m.label));
          })),
        React.createElement("div", { style: { fontSize: 11, opacity: 0.65, marginBottom: 10, lineHeight: 1.5 } }, modeHint),
        relayStandbyBar,
        relayBlock,
        namedBlock,
        updateInfo && updateInfo.updateAvailable
          ? React.createElement("div", {
              style: { fontSize: 12, lineHeight: 1.5, color: theme.warnText, background: theme.warnBannerBg,
                       border: "1px solid " + theme.warnBannerBorder,
                       padding: "7px 9px", borderRadius: 8, marginBottom: 8 }
            },
              makeT(currentLang())(
                "插件有新版本 " + updateInfo.latest + "（当前 " + updateInfo.current + "）：桌面端请在「插件 → 本插件详情页」更新（CLI / 服务器运行 dsh plugin --profile <名称> add dsh-pocket-ios@latest），完成后重启 DSH。",
                "Plugin update available: " + updateInfo.latest + " (current " + updateInfo.current + "). Update in DSH Desktop (Plugins → this plugin), or run `dsh plugin --profile <name> add dsh-pocket-ios@latest` for CLI/server profiles, then restart DSH."))
          : null,
        React.createElement("div", { style: { height: 1, background: theme.divider, margin: "10px 0" } }),
        React.createElement("div", { style: { display: "flex", gap: 14, alignItems: "flex-start", flexWrap: "wrap" } },
          remaining <= 0 && !pairValue.loading
            ? React.createElement("div", { style: { width: 148, height: 148, borderRadius: 8, border: "1px dashed " + theme.dashedBorder, display: "flex", flexDirection: "column", gap: 8, alignItems: "center", justifyContent: "center", fontSize: 12, flex: "0 0 148px", textAlign: "center", padding: 8 } },
                React.createElement("span", { style: { opacity: 0.65 } }, makeT(currentLang())("二维码已过期", "QR expired")),
                React.createElement("button", { type: "button", onClick: generatePair, style: chipPrimary }, makeT(currentLang())("重新生成", "Regenerate")))
            : pairValue.data && pairValue.data.qr
            ? React.createElement("img", { src: pairValue.data.qr, alt: makeT(currentLang())("扫码连接二维码", "Scan-to-connect QR"), style: { width: 148, height: 148, borderRadius: 8, background: theme.qrBg, padding: 5, border: "1px solid " + theme.qrBorder, flex: "0 0 148px" } })
            : React.createElement("div", { style: { width: 148, height: 148, borderRadius: 8, border: "1px dashed " + theme.dashedBorder, display: "flex", alignItems: "center", justifyContent: "center", fontSize: 12, opacity: 0.65, flex: "0 0 148px", textAlign: "center", padding: 8 } },
                pairValue.loading
                  ? makeT(currentLang())("正在生成二维码…", "Generating QR…")
                  : makeT(currentLang())(pairValue.error ? "二维码不可用（原因见下方）" : "二维码不可用", "QR unavailable")),
          React.createElement("div", { style: { flex: "1 1 220px", minWidth: 0 } },
            React.createElement("div", { style: { fontSize: 11, opacity: 0.55, marginBottom: 2 } }, makeT(currentLang())("剩余有效时间", "Time remaining")),
            React.createElement("div", { style: { fontSize: 13, fontWeight: 500, fontVariantNumeric: "tabular-nums", opacity: remaining > 0 ? 0.65 : 1, color: remaining > 0 ? theme.text : theme.warnText, marginBottom: 10 } },
              remaining > 0
                ? String(Math.floor(remaining / 60)).padStart(2, "0") + ":" + String(remaining % 60).padStart(2, "0")
                : makeT(currentLang())("已过期", "Expired")),
            // 端口回落提示：默认端口被占用时自动换了，用户不需要操作，
            // 但必须能看见——否则他只会看到「二维码不可用」而不知道原因。
            status && status.portFallback
              ? React.createElement("div", {
                  style: { fontSize: 11, color: theme.warnText, marginBottom: 6, lineHeight: 1.5 }
                }, makeT(currentLang())(
                  `端口 ${status.portFallback.from} 被占用，已自动改用 ${status.portFallback.to}`,
                  `Port ${status.portFallback.from} is taken; using ${status.portFallback.to} instead`))
              : null,
            React.createElement("div", { style: { fontSize: 11, opacity: 0.55, marginBottom: 2 } },
              activeMode === "relay"
                ? makeT(currentLang())("中继房间 ID", "Relay Room ID")
                : makeT(currentLang())("固定地址", "Fixed address")),
            React.createElement("div", { style: { display: "flex", gap: 8, alignItems: "center", flexWrap: "wrap", marginBottom: 10 } },
              React.createElement("div", { style: { fontSize: 12.5, wordBreak: "break-all", flex: "1 1 170px", minWidth: 0, fontFamily: activeMode === "relay" ? "ui-monospace, SFMono-Regular, monospace" : "inherit" } },
                activeMode === "relay"
                  ? ((status && status.relay && status.relay.roomId) || (loading ? makeT(currentLang())("检测中…", "Checking…") : "—"))
                  : (addressForMode
                    || (loading ? makeT(currentLang())("检测中…", "Checking…")
                      : status && status.state === "starting" ? (status.detail || makeT(currentLang())("正在启动，稍候…", "Starting, please wait…"))
                      : status && status.state === "error" ? makeT(currentLang())("获取失败", "Failed")
                      : makeT(currentLang())("当前方式还没有地址", "No address for this mode yet")))),
              React.createElement("button", {
                type: "button",
                onClick: function () {
                  var relayCopyVal = (pairValue && pairValue.url) || (status && status.address) || (status && status.relay && status.relay.roomId);
                  copy(activeMode === "relay" ? relayCopyVal : addressForMode, "url");
                },
                style: chipStyle
              }, copied === "url" ? makeT(currentLang())("已复制", "Copied") : (activeMode === "relay" ? makeT(currentLang())("复制配对链接", "Copy link") : makeT(currentLang())("复制", "Copy")))),
            React.createElement("div", { style: { fontSize: 11, opacity: 0.55, marginBottom: 4 } }, makeT(currentLang())("访问密码（手动登录用）", "Access PIN (manual login)")),
            React.createElement("div", { style: { display: "flex", gap: 6, alignItems: "center", flexWrap: "wrap" } },
              React.createElement("code", { style: { fontSize: 13, letterSpacing: 0.5, minWidth: 68 } }, showPin ? ((status && status.pin) || "—") : mask),
              React.createElement("button", { type: "button", onClick: function () { setShowPin(!showPin); }, style: chipStyle }, showPin ? makeT(currentLang())("隐藏", "Hide") : makeT(currentLang())("显示", "Show")),
              React.createElement("button", { type: "button", onClick: function () { copy(status && status.pin, "pin"); }, style: chipStyle }, copied === "pin" ? makeT(currentLang())("已复制", "Copied") : makeT(currentLang())("复制", "Copy")),
              React.createElement("button", { type: "button", disabled: busy, onClick: refreshPin, style: { padding: "4px 10px", borderRadius: 7, border: "1px solid " + theme.btnBorder, background: "transparent", color: theme.text, fontSize: 12, cursor: busy ? "default" : "pointer", opacity: busy ? 0.5 : 0.8 } }, busy ? makeT(currentLang())("生成中…", "Generating…") : makeT(currentLang())("随机更换", "Regenerate")),
              React.createElement("button", { type: "button", disabled: busy, onClick: function () { setEditing(!editing); setActionError(null); }, style: { padding: "4px 10px", borderRadius: 7, border: "1px solid " + theme.btnBorder, background: "transparent", color: theme.text, fontSize: 12, cursor: busy ? "default" : "pointer", opacity: busy ? 0.5 : 0.8 } }, editing ? makeT(currentLang())("收起", "Collapse") : makeT(currentLang())("自定义", "Custom"))),
            editing ? React.createElement("div", { style: { display: "flex", gap: 6, alignItems: "center", flexWrap: "wrap", marginTop: 8 } },
              React.createElement("input", {
                value: customPin, placeholder: makeT(currentLang())("8-64 位字母或数字", "8–64 letters or digits"),
                onChange: function (event) { setCustomPin(event.target.value); },
                style: { padding: "4px 8px", borderRadius: 6, border: "1px solid " + theme.inputBorder, background: theme.inputBg, color: theme.text, fontSize: 12, minWidth: 160 }
              }),
              React.createElement("button", { type: "button", disabled: busy, onClick: function () { savePin(customPin); }, style: chipPrimary }, makeT(currentLang())("保存", "Save")),
              React.createElement("span", { style: { fontSize: 11, opacity: 0.6 } }, makeT(currentLang())("保存后旧密码失效", "Old PIN stops working after saving"))) : null,
            // EasyTier：还没建 WireGuard 门户时，把该跑的命令直接摊出来（可复制）
            status && status.state === "needs-setup" && status.command
              ? React.createElement("div", { style: { marginTop: 10 } },
                  React.createElement("div", { style: { fontSize: 11, opacity: 0.68, lineHeight: 1.5, marginBottom: 6 } },
                    makeT(currentLang())("在电脑终端执行（需要 sudo，会创建虚拟网卡）：", "Run this in a terminal on your computer (needs sudo — it creates a virtual network interface):")),
                  React.createElement("pre", { style: { fontSize: 11, lineHeight: 1.5, background: theme.codeBg, border: "1px solid " + theme.subtleBorder, color: theme.text, borderRadius: 6, padding: 8, overflowX: "auto", margin: 0, whiteSpace: "pre-wrap", wordBreak: "break-all" } },
                    status.command),
                  React.createElement("div", { style: { display: "flex", gap: 8, marginTop: 6 } },
                    React.createElement("button", { type: "button", onClick: function () { copy(status.command, "cmd"); }, style: chipStyle }, copied === "cmd" ? makeT(currentLang())("已复制", "Copied") : makeT(currentLang())("复制命令", "Copy command")),
                    React.createElement("button", { type: "button", onClick: refreshStatus, style: chipStyle }, makeT(currentLang())("已执行，刷新", "Done, refresh"))))
              : null,
            // EasyTier：门户就绪后提示手机端用 WireGuard 导入
            status && status.hint
              ? React.createElement("div", { style: { fontSize: 11, color: theme.brandText, marginTop: 8, lineHeight: 1.5 } }, status.hint)
              : null,
            // 部分客户端（如 Streisand）的「扫码」只认订阅 URL，不认配置文本。
            // 给一个复制按钮，让用户直接粘贴配置，不用跟二维码较劲。
            status && status.config
              ? React.createElement("div", { style: { display: "flex", gap: 8, marginTop: 6, alignItems: "center", flexWrap: "wrap" } },
                  React.createElement("button", { type: "button", onClick: function () { copy(status.config, "wg"); }, style: chipStyle },
                    copied === "wg" ? makeT(currentLang())("已复制配置", "Config copied") : makeT(currentLang())("复制 WireGuard 配置", "Copy WireGuard config")),
                  React.createElement("span", { style: { fontSize: 11, opacity: 0.6 } },
                    makeT(currentLang())("客户端的扫码不支持时，用这个粘贴导入", "Paste this if your client's scanner won't take it")))
              : null,
            // Shadowrocket / 代理类客户端：给订阅 URL，配置里带了「10.14.14.0/24 走 SOCKS5」的规则
            status && status.confUrl
              ? React.createElement("div", { style: { marginTop: 8, paddingTop: 8, borderTop: "1px dashed " + theme.dashedBorder } },
                  React.createElement("div", { style: { fontSize: 11, opacity: 0.68, marginBottom: 4 } },
                    makeT(currentLang())("用 Shadowrocket 这类代理 App：把下面这个地址填进「从 URL 下载配置」", "For proxy apps like Shadowrocket: paste this into \"download config from URL\"")),
                  React.createElement("div", { style: { display: "flex", gap: 8, alignItems: "center", flexWrap: "wrap" } },
                    React.createElement("code", { style: { fontSize: 11, wordBreak: "break-all", flex: "1 1 200px", minWidth: 0 } }, status.confUrl),
                    React.createElement("button", { type: "button", onClick: function () { copy(status.confUrl, "conf"); }, style: chipStyle },
                      copied === "conf" ? makeT(currentLang())("已复制", "Copied") : makeT(currentLang())("复制", "Copy"))),
                  React.createElement("div", { style: { fontSize: 11, opacity: 0.6, marginTop: 4, lineHeight: 1.5 } },
                    makeT(currentLang())("它会把 10.14.14.0/24 显式指向 SOCKS5，绕开代理 App 对私有网段的直连。", "It routes 10.14.14.0/24 to SOCKS5 explicitly, bypassing the app's private-subnet shortcut.")))
              : null,
            actionError ? React.createElement("div", { style: { fontSize: 11, color: theme.errorText, marginTop: 6 } }, actionError) : null,
            (status && status.error) ? React.createElement("div", { style: { fontSize: 11, color: theme.warnText, marginTop: 6, lineHeight: 1.5 } }, status.error) : null,
            pairValue.error ? React.createElement("div", { style: { fontSize: 11, color: theme.errorText, marginTop: 6 } }, pairValue.error) : null,
            null)));
    }

    // 连接总览：本机走哪条路、谁连过、还有哪些 DSH 节点。
    //
    // 数据来源分两级：
    //   ① 首选 overview —— 一次给全（本机 + 已接入设备 + 其它节点）。
    //      分开发几个 RPC 会拿到互相矛盾的快照（切模式的一瞬间，地址和状态分属前后）。
    //   ② 宿主端还没更新到有 overview 时，退回 mode.status —— 至少把「本机走哪条路」
    //      显示出来，卡片不会因为后端没升级就整块消失。
    function OverviewCard(props) {
      var theme = props.theme || getTheme(false);
      var t = makeT(currentLang());
      var st = React.useState({ loading: true, data: null });
      var state = st[0], setState = st[1];
      var cleanState = React.useState(false);
      var cleaning = cleanState[0], setCleaning = cleanState[1];

      var load = function () {
        if (!props.rpcCall) { setState({ loading: false, data: null }); return; }
        Promise.resolve(props.rpcCall("overview", {})).then(unwrapRpc).then(function (d) {
          if (d && d.self) { setState({ loading: false, data: d }); return; }
          throw new Error("empty overview");
        }).catch(function () {
          Promise.resolve(props.rpcCall("mode.status", {})).then(unwrapRpc).then(function (m) {
            if (!m) { setState({ loading: false, data: null }); return; }
            setState({ loading: false, data: { self: m, devices: [], peers: [] } });
          }).catch(function () { setState({ loading: false, data: null }); });
        });
      };

      React.useEffect(function () {
        load();
        var timer = setInterval(load, 15000);
        return function () { clearInterval(timer); };
      }, [props.refreshKey]);

      // 清理同家族的旧记录：每个家族只留最近那条。
      // 不做自动清理——用户可能想保留旧设备的凭据，所以只在他点的时候执行。
      var cleanupDevices = function () {
        if (cleaning || !props.rpcCall) return;
        setCleaning(true);
        Promise.resolve(props.rpcCall("device.cleanup", {})).then(unwrapRpc).then(function () {
          setCleaning(false);
          load();
        }).catch(function () { setCleaning(false); });
      };

      // 两级都拿不到就整块不显示：上面还有二维码等关键功能，
      // 不能因为总览失败在用户眼前留一块空白或一条红字。
      if (state.loading || !state.data) return null;

      var d = state.data;
      var self = d.self || {};
      var devices = d.devices || [];
      var peers = d.peers || [];

      var ago = function (ms) {
        if (!ms) return t("从未", "never");
        var diff = Date.now() - ms;
        if (diff < 0) diff = 0;
        var m = Math.floor(diff / 60000);
        if (m < 1) return t("刚刚", "just now");
        if (m < 60) return m + t(" 分钟前", " min ago");
        var h = Math.floor(m / 60);
        return h < 24 ? h + t(" 小时前", " h ago") : Math.floor(h / 24) + t(" 天前", " d ago");
      };

      var ready = self.state === "ready";
      var onlinePeers = peers.filter(function (p) { return p.online; }).length;

      var dot = function (ok) {
        return React.createElement("span", {
          style: {
            width: 8, height: 8, borderRadius: 4, flex: "0 0 8px",
            background: ok ? theme.dotOk : theme.dotOff, display: "inline-block"
          }
        });
      };

      var rowStyle = { display: "flex", alignItems: "center", gap: 8, padding: "4px 0", fontSize: 12.5, minWidth: 0 };
      var dim = { opacity: 0.62, whiteSpace: "nowrap", flex: "0 0 auto" };
      var labelStyle = { minWidth: 0, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" };
      // 分组标题：本机 / 其它 DSH 节点，一眼能分清是「这台」还是「别的机器」。
      var groupTitle = {
        fontSize: 11, fontWeight: 600, opacity: .55, margin: "0 0 2px",
        display: "flex", alignItems: "center", gap: 6
      };
      var divider = { height: 1, background: theme.divider, margin: "10px 0" };

      // 本机组
      var selfRows = [
        React.createElement("div", { key: "self", style: rowStyle },
          dot(ready),
          React.createElement("span", { style: Object.assign({}, labelStyle, { fontWeight: 600, flex: "0 0 auto" }) },
            ready ? t("已就绪", "Ready") : t("未就绪", "Not ready")),
          React.createElement("span", { style: Object.assign({}, labelStyle, { flex: "1 1 auto", opacity: .7 }) },
            (self.label || self.mode || "") + (self.address ? ((self.label || self.mode) ? " · " : "") + self.address : ""))),
      ];

      // 本机机器名：回答「我现在这台是哪台」。手机端主机默认名能对上时不用猜。
      if (self.machine) {
        selfRows.push(React.createElement("div", {
          key: "self-machine",
          style: { fontSize: 11, opacity: .5, marginLeft: 16, marginTop: 2, display: "flex", alignItems: "center", gap: 6 }
        },
          React.createElement("span", null, t("本机", "Machine") + " " + self.machine),
          React.createElement("button", {
            type: "button",
            onClick: function (e) { e.stopPropagation(); try { navigator.clipboard.writeText(self.machine) } catch (_) {} },
            style: { border: "none", background: "transparent", color: "inherit", cursor: "pointer", padding: 0, fontSize: 11, textDecoration: "underline" }
          }, t("复制", "copy"))));
      }

      if (self.error) {
        selfRows.push(React.createElement("div", {
          key: "self-err",
          style: { fontSize: 11, color: theme.warnText, marginLeft: 16, marginTop: 2, lineHeight: 1.5 }
        }, String(self.error).slice(0, 160)));
      }

      // 客户端：挂在本机下面，因为它们连的是「这一台」。
      var shown = devices.slice(0, 3);
      var rest = devices.length - shown.length;
      var dupCount = devices.reduce(function (n, dev) { return n + Math.max(0, (dev.count || 1) - 1); }, 0);

      var clientRows = shown.map(function (dev, i) {
        return React.createElement("div", { key: "dev" + i, style: rowStyle },
          dot(Date.now() - (dev.lastUsedAt || 0) < 3600000),
          React.createElement("span", { style: Object.assign({}, labelStyle, { flex: "1 1 auto" }) },
            (dev.name || t("未知客户端", "unknown client")) + (dev.count > 1 ? " ×" + dev.count : "")),
          React.createElement("span", { style: dim }, ago(dev.lastUsedAt)));
      });
      if (rest > 0) {
        clientRows.push(React.createElement("div", {
          key: "dev-rest", style: Object.assign({}, rowStyle, dim, { paddingLeft: 16 })
        }, t("还有 " + rest + " 台", rest + " more")));
      }

      if (devices.length) {
        selfRows.push(React.createElement("div", {
          key: "clients-title",
          style: { fontSize: 11, opacity: .45, margin: "6px 0 0", display: "flex", alignItems: "center" }
        },
          React.createElement("span", null, t("已连接的客户端", "Clients")),
          dupCount > 0
            ? React.createElement("button", {
                onClick: function (e) { e.stopPropagation(); cleanupDevices(); },
                disabled: cleaning,
                style: {
                  marginLeft: "auto", padding: "1px 7px", borderRadius: 6,
                  border: "1px solid " + theme.btnBorder, background: theme.btnBg, color: theme.text,
                  fontSize: 10.5, cursor: cleaning ? "default" : "pointer", opacity: cleaning ? .5 : 1
                }
              }, t("清理 " + dupCount + " 条重复", "clean " + dupCount + " dup"))
            : null));
        selfRows.push(React.createElement("div", { key: "clients" }, clientRows));
      }

      // 其它节点组
      var peerRows = peers.map(function (peer, i) {
        return React.createElement("div", { key: "peer" + i, style: rowStyle },
          dot(Boolean(peer.online)),
          React.createElement("span", { style: Object.assign({}, labelStyle, { flex: "0 0 auto", fontWeight: 500 }) },
            peer.name || peer.id),
          React.createElement("span", { style: Object.assign({}, labelStyle, { flex: "1 1 auto", opacity: .5 }) },
            peer.address || ""),
          React.createElement("span", { style: dim },
            peer.online
              ? (peer.rttMs != null ? peer.rttMs + "ms" : t("在线", "online"))
              : t("不可达", "unreachable")));
      });

      return React.createElement("div", {
        style: {
          display: "flex", flexDirection: "column", width: "100%", boxSizing: "border-box",
          padding: 14, borderRadius: 12, border: "1px solid " + theme.cardBorder, background: theme.cardBg, color: theme.text
        }
      },
        React.createElement("div", { style: { fontWeight: 600, fontSize: 14, marginBottom: 8 } },
          t("连接状态", "Connection status")),

        React.createElement("div", { style: groupTitle }, t("本机", "This machine")),
        React.createElement("div", null, selfRows));
    }
    // 使用说明与下载。之前它只是二维码卡里一个 chip，后来被我缩成 10.5px 的脚注，
    // 实际上「怎么用」是用户第一次进来最需要的东西，应该有正常字号和独立位置。
    function HelpCard(props) {
      var theme = (props && props.theme) || getTheme(false);
      var t = makeT(currentLang());
      var link = {
        display: "inline-flex", alignItems: "center", gap: 4,
        padding: "5px 11px", borderRadius: 8, border: "1px solid " + theme.btnBorder,
        background: theme.btnBg, fontSize: 12.5, color: theme.linkColor, textDecoration: "none", whiteSpace: "nowrap"
      };
      return React.createElement("div", {
        style: {
          display: "flex", flexDirection: "column", width: "100%", boxSizing: "border-box",
          padding: "12px 14px", borderRadius: 12, border: "1px solid " + theme.cardBorder, background: theme.cardBg, color: theme.text
        }
      },
        React.createElement("div", { style: { fontWeight: 600, fontSize: 14, marginBottom: 2 } },
          t("使用说明与下载", "Guide and downloads")),
        React.createElement("div", { style: { fontSize: 11.5, opacity: .6, marginBottom: 8 } },
          t("完整的功能介绍、连接方式对比和常见问题都在文档站。", "Features, connection options and FAQ live on the docs site.")),
        React.createElement("div", { style: { display: "flex", gap: 8, flexWrap: "wrap" } },
          React.createElement("a", { href: DOC_URL, target: "_blank", rel: "noreferrer", style: link },
            t("使用说明", "Guide")),
          React.createElement("a", { href: APP_STORE_URL, target: "_blank", rel: "noreferrer", style: link },
            t("App Store 下载", "App Store")),
          React.createElement("a", { href: REPO_URL, target: "_blank", rel: "noreferrer", style: link },
            "GitHub"),
          // 直达「多台 DSH 之间互相连接」一节。
          React.createElement("a", { href: DOC_URL + "#%E5%A4%9A%E5%8F%B0-dsh-%E4%B9%8B%E9%97%B4%E4%BA%92%E7%9B%B8%E8%BF%9E%E6%8E%A5", target: "_blank", rel: "noreferrer", style: link },
            t("多台 DSH 互连", "Multi-DSH")),
          React.createElement("a", { href: KOFI_URL, target: "_blank", rel: "noreferrer", style: link },
            t("请作者喝杯咖啡", "Buy me a coffee"))));
    }

    function PeersCard(props) {
      var theme = props.theme || getTheme(false);
      var t = makeT(currentLang());
      var st = React.useState({ loading: true, peers: [], error: null });
      var state = st[0], setState = st[1];
      var nameState = React.useState("");
      var name = nameState[0], setName = nameState[1];
      var addrState = React.useState("");
      var addr = addrState[0], setAddr = addrState[1];
      var busyState = React.useState(false);
      var busy = busyState[0], setBusy = busyState[1];
      var errState = React.useState(null);
      var actionError = errState[0], setActionError = errState[1];
      // 默认收起：多数用户只有一个 DSH，这块对他没用，不该占主页位置。
      var openState = React.useState(false);
      var open = openState[0], setOpen = openState[1];

      var load = function () {
        if (!props.rpcCall) { setState({ loading: false, peers: [], error: null }); return; }
        Promise.resolve(props.rpcCall("peers.list", {})).then(unwrapRpc).then(function (d) {
          setState({ loading: false, peers: (d && d.peers) || [], error: null });
        }).catch(function (e) {
          setState({ loading: false, peers: [], error: String((e && e.message) || e) });
        });
      };

      React.useEffect(function () { load(); }, []);

      var add = function () {
        if (busy) return;
        var address = String(addr || "").trim();
        if (!address) { setActionError(t("请填写地址", "Address required")); return; }
        setBusy(true); setActionError(null);
        Promise.resolve(props.rpcCall("peers.add", { name: String(name || "").trim(), address: address }))
          .then(unwrapRpc).then(function (d) {
            setBusy(false);
            setState({ loading: false, peers: (d && d.peers) || [], error: null });
            setName(""); setAddr("");
          }).catch(function (e) {
            setBusy(false);
            setActionError(String((e && e.message) || e));
          });
      };

      var remove = function (id) {
        if (busy) return;
        setBusy(true); setActionError(null);
        Promise.resolve(props.rpcCall("peers.remove", { id: id })).then(unwrapRpc).then(function (d) {
          setBusy(false);
          setState({ loading: false, peers: (d && d.peers) || [], error: null });
        }).catch(function (e) {
          setBusy(false);
          setActionError(String((e && e.message) || e));
        });
      };

      // 旧版宿主端没有 peers.*，这时整块不渲染，避免给用户一个按不动的表单。
      if (state.loading || state.error) return null;

      var inputStyle = {
        padding: "5px 8px", borderRadius: 7, border: "1px solid " + theme.inputBorder,
        fontSize: 12, minWidth: 0, outline: "none", background: theme.inputBg, color: theme.text
      };
      var chip = {
        padding: "5px 10px", borderRadius: 7, border: "1px solid " + theme.btnBorder,
        background: theme.btnBg, color: theme.text, fontSize: 12, cursor: "pointer"
      };

      var rows = state.peers.map(function (peer) {
        return React.createElement("div", {
          key: peer.id,
          style: { display: "flex", alignItems: "center", gap: 8, padding: "5px 0", fontSize: 12 }
        },
          React.createElement("span", { style: { fontWeight: 500 } }, peer.name || peer.id),
          React.createElement("span", { style: { opacity: .62, flex: "1 1 auto", minWidth: 0, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" } },
            peer.address),
          React.createElement("button", {
            onClick: function () { remove(peer.id); },
            style: Object.assign({}, chip, { padding: "3px 8px", color: theme.errorText }),
            title: t("移除", "Remove")
          }, "×"));
      });

      var header = React.createElement("div", {
        onClick: function () { setOpen(!open); },
        style: { display: "flex", alignItems: "center", gap: 8, cursor: "pointer" }
      },
        React.createElement("span", { style: { fontWeight: 600, fontSize: 13 } },
          t("跨机器协作", "Cross-machine")),
        React.createElement("span", { style: { fontSize: 12, opacity: .55, flex: "1 1 auto" } },
          state.peers.length ? state.peers.length + "" : t("未添加", "none")),
        React.createElement("svg", { width: 12, height: 12, viewBox: "0 0 12 12", fill: "none", stroke: "currentColor", strokeWidth: 1.5, strokeLinecap: "round", strokeLinejoin: "round", style: { opacity: .5, transform: open ? "rotate(0deg)" : "rotate(-90deg)", transition: "transform 0.15s" } },
          React.createElement("path", { d: "M3 4.5L6 7.5L9 4.5" })));

      if (!open) {
        return React.createElement("div", {
          style: {
            display: "flex", flexDirection: "column", width: "100%", boxSizing: "border-box",
            padding: "10px 14px", borderRadius: 12, border: "1px solid " + theme.cardBorder, background: theme.cardBg, color: theme.text
          }
        }, header);
      }

      return React.createElement("div", {
        style: {
          display: "flex", flexDirection: "column", width: "100%", boxSizing: "border-box",
          padding: 14, borderRadius: 12, border: "1px solid " + theme.cardBorder, background: theme.cardBg, color: theme.text
        }
      },
        header,
        React.createElement("div", { style: { fontSize: 11, opacity: .6, marginBottom: 8, lineHeight: 1.5 } },
          t("这是本机去连别的 DSH（让助手发消息过去）。和手机端「主机」不是一个方向——那里是手机记住了哪些机器。插件不预置任何节点。", "This machine → other DSH instances. The app's Hosts list is the opposite direction.")),

        rows.length ? rows : React.createElement("div", { style: { fontSize: 12, opacity: .62, padding: "4px 0 8px" } },
          t("还没有添加节点", "No nodes yet")),

        React.createElement("div", { style: { display: "flex", gap: 6, marginTop: 6, flexWrap: "wrap" } },
          React.createElement("input", {
            value: name,
            onChange: function (e) { setName(e.target.value); },
            placeholder: t("名称（可选）", "Name (optional)"),
            style: Object.assign({}, inputStyle, { flex: "0 1 110px" })
          }),
          React.createElement("input", {
            value: addr,
            onChange: function (e) { setAddr(e.target.value); },
            placeholder: "https://host:8443",
            style: Object.assign({}, inputStyle, { flex: "1 1 180px" })
          }),
          React.createElement("button", {
            onClick: add,
            disabled: busy,
            style: Object.assign({}, chip, busy ? { opacity: .5 } : null)
          }, t("添加", "Add"))),

        actionError
          ? React.createElement("div", { style: { fontSize: 11, color: theme.errorText, marginTop: 6 } }, actionError)
          : null);
    }



    function MobileAccessPanel(props) {
      var lang = useLang();
      var theme = useTheme();
      var t = makeT(lang);
      var verState = React.useState(null);
      var pluginVersion = verState[0];
      var setPluginVersion = verState[1];
      var modeSyncState = React.useState("");
      var modeSyncKey = modeSyncState[0];
      var setModeSyncKey = modeSyncState[1];
      return React.createElement("div", {
        style: {
          width: "100%", maxWidth: 680, display: "flex", flexDirection: "column", gap: 12,
          color: theme.text, colorScheme: theme.isDark ? "dark" : "light"
        }
      },
        React.createElement("div", { style: { display: "flex", alignItems: "baseline", justifyContent: "space-between", padding: "2px 2px 0" } },
          React.createElement("div", { style: { fontSize: 18, fontWeight: 600, letterSpacing: "-0.01em" } }, "DSH Pocket iOS")),
        // 顺序按用户意图：标题 → 连接方式（扫码/切换）→ 状态总览 → 使用说明与下载 → 跨机器协作 → 插件版本号。
        React.createElement(AccessPanelCard, { rpcCall: props.rpcCall, onVersion: setPluginVersion, onStatusChange: setModeSyncKey, theme: theme }),
        React.createElement(OverviewCard, { rpcCall: props.rpcCall, refreshKey: modeSyncKey, theme: theme }),
        React.createElement(HelpCard, { theme: theme }),
        React.createElement(PeersCard, { rpcCall: props.rpcCall, theme: theme }),
        React.createElement("div", {
          style: { fontSize: 11.5, opacity: 0.55, textAlign: "center", padding: "2px 0 4px", fontVariantNumeric: "tabular-nums" }
        }, t("插件版本 ", "Plugin version ") + "dsh-pocket-ios " + (pluginVersion ? "v" + pluginVersion : "")));
    }

    // ===== 明暗双态主题自动探测与语义色板（防止 DSH 深色模式下白底白字） =====
    function parseRgbColor(str) {
      if (!str || typeof str !== "string") return null;
      var m = str.match(/rgba?\(\s*(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)(?:\s*,\s*(\d+(?:\.\d+)?))?\s*\)/i);
      if (!m) return null;
      return {
        r: Number(m[1]),
        g: Number(m[2]),
        b: Number(m[3]),
        a: m[4] === undefined ? 1 : Number(m[4])
      };
    }

    function colorLuminance(rgb) {
      if (!rgb) return null;
      return 0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b;
    }

    function detectDarkTheme() {
      try {
        var root = typeof document !== "undefined" ? document.documentElement : null;
        var body = typeof document !== "undefined" ? document.body : null;
        var nodes = [root, body];
        for (var i = 0; i < nodes.length; i += 1) {
          var el = nodes[i];
          if (!el) continue;
          var attrs = ["data-theme", "data-color-scheme", "data-mode", "data-appearance"];
          for (var j = 0; j < attrs.length; j += 1) {
            var val = String(el.getAttribute && el.getAttribute(attrs[j]) || "").toLowerCase();
            if (val.indexOf("dark") >= 0) return true;
            if (val.indexOf("light") >= 0) return false;
          }
          var cls = " " + String(el.className || "").toLowerCase() + " ";
          if (/\s(dark|theme-dark|dark-mode|is-dark)\s/.test(cls)) return true;
          if (/\s(light|theme-light|light-mode|is-light)\s/.test(cls)) return false;
        }
        if (typeof window !== "undefined" && typeof window.getComputedStyle === "function") {
          for (var k = 0; k < nodes.length; k += 1) {
            var target = nodes[k];
            if (!target) continue;
            var cs = window.getComputedStyle(target);
            if (!cs) continue;
            var scheme = String(cs.colorScheme || "").trim().toLowerCase();
            if (scheme === "dark") return true;
            if (scheme === "light") return false;
            var bg = parseRgbColor(cs.backgroundColor);
            if (bg && bg.a > 0.1) {
              var bgLum = colorLuminance(bg);
              if (bgLum !== null) return bgLum < 128;
            }
          }
          // 兜底：若宿主背景透明但文字已切成浅色（> 145），即处于深色界面，绝不能配白底。
          var textTarget = body || root;
          if (textTarget) {
            var textCs = window.getComputedStyle(textTarget);
            var fg = parseRgbColor(textCs && textCs.color);
            var fgLum = colorLuminance(fg);
            if (fgLum !== null && fgLum > 145) return true;
          }
        }
        if (typeof window !== "undefined" && typeof window.matchMedia === "function") {
          return Boolean(window.matchMedia("(prefers-color-scheme: dark)").matches);
        }
      } catch (e) { /* 兜底浅色 */ }
      return false;
    }

    function getTheme(isDark) {
      if (isDark) {
        return {
          isDark: true,
          cardBg: "rgba(255,255,255,.055)",
          cardBorder: "rgba(255,255,255,.11)",
          subtleBg: "rgba(255,255,255,.04)",
          subtleBorder: "rgba(255,255,255,.09)",
          codeBg: "rgba(0,0,0,.32)",
          inputBg: "rgba(0,0,0,.30)",
          inputBorder: "rgba(255,255,255,.18)",
          btnBg: "rgba(255,255,255,.07)",
          btnBorder: "rgba(255,255,255,.14)",
          divider: "rgba(255,255,255,.10)",
          dashedBorder: "rgba(255,255,255,.22)",
          text: "#eceff4",
          brand: "#1e9e7a",
          brandText: "#5eead4",
          brandSoftBg: "rgba(94,234,212,.12)",
          brandSoftBorder: "rgba(94,234,212,.28)",
          brandActiveBg: "rgba(94,234,212,.18)",
          linkColor: "#5eead4",
          warnText: "#fbbf24",
          warnBannerBg: "rgba(251,191,36,.14)",
          warnBannerBorder: "rgba(251,191,36,.28)",
          errorText: "#f87171",
          successText: "#34d399",
          dotOk: "#34d399",
          dotOff: "rgba(255,255,255,.30)",
          qrBg: "#ffffff",
          qrBorder: "rgba(255,255,255,.18)"
        };
      }
      return {
        isDark: false,
        cardBg: "#ffffff",
        cardBorder: "rgba(0,0,0,.08)",
        subtleBg: "rgba(0,0,0,.03)",
        subtleBorder: "rgba(0,0,0,.07)",
        codeBg: "rgba(0,0,0,.04)",
        inputBg: "#ffffff",
        inputBorder: "rgba(0,0,0,.14)",
        btnBg: "#ffffff",
        btnBorder: "rgba(0,0,0,.12)",
        divider: "rgba(0,0,0,.06)",
        dashedBorder: "rgba(0,0,0,.15)",
        text: "#171717",
        brand: "#147A5E",
        brandText: "#147A5E",
        brandSoftBg: "rgba(20,122,94,.08)",
        brandSoftBorder: "rgba(20,122,94,.22)",
        brandActiveBg: "rgba(20,122,94,.12)",
        linkColor: "#0f766e",
        warnText: "#92400e",
        warnBannerBg: "rgba(245,158,11,.14)",
        warnBannerBorder: "rgba(245,158,11,.26)",
        errorText: "#b91c1c",
        successText: "#0a7f5a",
        dotOk: "#14a06e",
        dotOff: "#c8ccd2",
        qrBg: "#ffffff",
        qrBorder: "rgba(0,0,0,.06)"
      };
    }

    function useTheme() {
      var state = React.useState(detectDarkTheme);
      var isDark = state[0];
      var setIsDark = state[1];
      React.useEffect(function () {
        var sync = function () { setIsDark(detectDarkTheme()); };
        sync();
        var observers = [];
        if (typeof MutationObserver !== "undefined" && typeof document !== "undefined") {
          var targets = [document.documentElement, document.body];
          for (var i = 0; i < targets.length; i += 1) {
            if (!targets[i]) continue;
            var ob = new MutationObserver(sync);
            ob.observe(targets[i], {
              attributes: true,
              attributeFilter: ["class", "style", "data-theme", "data-color-scheme", "data-mode", "data-appearance"]
            });
            observers.push(ob);
          }
        }
        var mql = (typeof window !== "undefined" && typeof window.matchMedia === "function")
          ? window.matchMedia("(prefers-color-scheme: dark)")
          : null;
        if (mql) {
          if (typeof mql.addEventListener === "function") mql.addEventListener("change", sync);
          else if (typeof mql.addListener === "function") mql.addListener(sync);
        }
        return function () {
          for (var j = 0; j < observers.length; j += 1) observers[j].disconnect();
          if (mql) {
            if (typeof mql.removeEventListener === "function") mql.removeEventListener("change", sync);
            else if (typeof mql.removeListener === "function") mql.removeListener(sync);
          }
        };
      }, []);
      return getTheme(isDark);
    }

    // 每个注册各自兜底。
    //
    // 为什么需要：apply() 是串行执行的，任何一处抛错都会让后面的全部不执行。
    // 更糟的是「整个 client 包加载失败」（例如 dsh.client.inject 里写了没装的包）时，
    // 连排在最前面的注册也一起消失，界面上表现为「无界面入口」——所有功能一起没。
    // 有了这层，最坏情况只是「新加的那块不显示」，已经工作的部分照旧。
    function safeRegister(name, fn) {
      try {
        fn();
      } catch (error) {
        try {
          console.warn("[dsh-pocket-ios] 注册失败，已跳过: " + name, error);
        } catch { /* console 不可用就算了 */ }
      }
    }

    function apply(ctx) {
      var rpcCall = function (endpoint, payload) {
        return Promise.resolve(ctx.connection.rpc.call("/dsh-pocket-ios", endpoint || "tailscale.status", payload || {}));
      };
      function MobileAccessSection() { return React.createElement(MobileAccessPanel, { rpcCall: rpcCall }); }

      safeRegister("settings.section", function () {
        ctx.slots.inject("settings.section", function () {
          return ctx.slots.register({
            name: "settings.section",
            id: "pocket-ios",
            order: 2,
            label: function () { return currentLang() === "zh" ? "手机访问（iOS）" : "Phone access (iOS)"; },
            inject: function () { return { rpcCall: rpcCall }; }
          }, MobileAccessSection);
        });
      });
    }

    module.exports = { name: "dsh-pocket-ios", inject: ["slots", "connection"], apply: apply };
    return module.exports;
  }
});
