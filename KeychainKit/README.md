# KeychainKit（macOS 共享库）

给仓库里各个 macOS 应用复用的 Keychain 读写小模块，做成同级独立 Swift Package。
API Key、Token、密码这类敏感数据存系统登录钥匙串（`~/Library/Keychains/login.keychain-db`），
不再明文写在 UserDefaults plist 或仓库文件里。

## 使用

```swift
// Package.swift
.package(path: "../KeychainKit")
// target dependencies
.product(name: "KeychainKit", package: "KeychainKit")
```

```swift
import KeychainKit

let store = KeychainStore(service: "com.caojun.webfilm.tmdb")
try store.saveString("your-api-key", account: "tmdb_api_key")
let key = try store.readString(account: "tmdb_api_key") // 不存在返回 nil
try store.delete(account: "tmdb_api_key")
```

要求 macOS 12+，`swift-tools-version:5.9`。

## 接口

- `KeychainStore(service:)`：一个 service 对应一组条目，建议用 `<bundle-id>.<用途>`，account 用具体 key 名
- `readString(account:)` / `readData(account:)`：读取，条目不存在返回 `nil`，其他失败抛 `KeychainError`
- `saveString(_:account:)` / `saveData(_:account:)`：新增或更新；空值等价于删除
- `delete(account:)`：删除，条目不存在也视为成功
- `contains(account:)`：判断是否存在（不读取内容）
- `migrateFromDefaults(legacyKey:account:defaults:)`：把旧版存在 UserDefaults 里的明文值迁移进 Keychain，
  只有写入成功才移除旧值；Keychain 已有值时保留 Keychain 值
- `KeychainError`：`.osStatus(OSStatus)`（Security 框架错误码）或 `.invalidUTF8`

## 使用约定

- 每个应用用自己独立的 service 前缀，避免不同应用读写到同一个条目。
- 在 `SettingsStore` 这类设置入口里调用：读取失败或不存在返回空，保存失败给出提示，不要把 Key 回退写回明文 plist。
- 本地 ad-hoc 签名的应用每次重新编译后 cdhash 会变化，macOS 可能弹出「xxx 想访问钥匙串中的密钥」；点「始终允许」即可。
  正式签名（Developer ID）的应用只要签名身份稳定就不会每次提示。
- 只要根目录项目包含 `Package.swift`、没有 `app.json`，`AppInstaller` 会自动识别为「共享库」；
  Swift 应用的 `Package.swift` 里通过 `.package(path: "../KeychainKit")` 引用后，共享库改动也会计入源码指纹。
