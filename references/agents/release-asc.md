# 1.46 发布：Xcode 没登录账号也能发（用 ASC API 建描述文件）

`xcodebuild -exportArchive` 报 `No Accounts / No profiles` 时**不要等账号登录**：

1. 兼容性账号在 ASC 里仍可用，直接用 API：
   - `GET /v1/bundleIds` 找 bundle（本项目 `WMY7L2T3WD`）
   - `GET /v1/certificates` 找分发证书，**按 serial 与钥匙串匹配**
     （`security find-certificate -c "Apple Distribution: …" -p | openssl x509 -noout -serial`）
   - `POST /v1/profiles`（`profileType: IOS_APP_STORE`）+ 下载 `profileContent`
   - base64 写入 `~/Library/MobileDevice/Provisioning Profiles/<id>.mobileprovision`
2. `ExportOptions.plist` 改 `signingStyle=manual` + `provisioningProfiles` 映射，
   再 `xcodebuild -exportArchive`。

