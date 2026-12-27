# 升级 + Upgrade Guard 实测记录（Starknet Sepolia）

本文件记录 2026-12-28 在 Starknet Sepolia 上完成的「可升级钱包合约 + 升级安全检查」完整演示。

## 地址与别名（`sncast alias list`）

| 别名 | 地址 | 说明 |
| --- | --- | --- |
| `wallet01` | `0x63587baf23103c33751f56d075180db1eec8a36769bccc2cdb5af0e8c69c15b` | 账户 `mywallet`（owner） |
| `wallet02` | `0x7dbf4163dfd98b06f9734c9a49ccc08599d60483782ea96a9b78b62b04132df` | 账户 `wallet02` |
| `mock` | `0x01149c121145ddd793ba664a4a08dd07a5980916e6ba6e70e033922197f106ad` | MockToken（最小 ERC20） |
| `strk` | `0x04718f5a0fc34cc1af16a1cdee98ffb20c31f5cd61d6ab07201858f4287c938d` | Sepolia STRK |
| `wallet` | `0x01cc62c9128044f6c8d2d6bb2ae94cefb3332ecaa331a452299a7861274db39c` | 旧版 SimpleWallet（无 upgrade 入口） |
| `wallet-upg` | `0x0324169f565540344918c9fce9378425aaa77dee00a8e2c29cc1d1b9b9433d47` | **可升级钱包**（本次 demo 的主角） |

## 版本与 class hash

| 版本 | Class hash | 说明 |
| --- | --- | --- |
| v1（`tag: v1-upgradeable`） | `0x054e2f3ee9c9a075ada0021cc85bb7c4d8b8cd5bdd1c31b3209f618684fc9bf9` | 加上了仅 owner 可调的 `upgrade(new_class_hash)` |
| v2（`tag: v2-good`） | `0x02ad06f008329870ff0097249f396f30ef6188e51f841baab0ce117781f7340b` | 新增 `total_sent` 存储槽 + `get_total_sent()` + `version()` |
| v2 破坏版（仅本地对比，未升级） | — | 把存储变量 `owner` 改名为 `admin` |

v1 → v2-good 是**只追加**变更（新存储槽 + 新函数），存储布局兼容；v2-broken 是破坏性变更（旧槽 `sn_keccak("owner")` 消失）。

## 步骤 1：Upgrade Guard 先体检

生成 v1 / v2-good / v2-broken 三份编译产物到 `artifacts/`：

```bash
scarb build
cp target/dev/simple_wallet_SimpleWallet.contract_class.json artifacts/v1_upgradeable.contract_class.json  # 在 v1 代码上
# ... 改代码为 v2 后重新 scarb build 并复制 ...
```

在 `starknet-upgrade-guard` 目录下：

```bash
# 破坏版：把 owner 改名为 admin
cargo run -- diff artifacts/v1_upgradeable.contract_class.json artifacts/v2_broken.contract_class.json
```

```
Upgrade check: INCOMPATIBLE (1 breaking, 0 warning, 1 info)

BREAKING
  [STORAGE_SLOT_MISSING] Storage slot 0x2016836a56b71f0d02689e69e326f4f4c1b9057164ef592671cf0d37c8040c0
  is used by the old class but not by the new class. A storage variable was renamed, removed, or a component
  layout changed; data at this slot becomes inaccessible or is reinterpreted after the upgrade.

INFO
  [STORAGE_SLOT_ADDED] New storage slot 0x23ec0bb4210edd5cba85afd05127efcd2fc6a781bfed49188da1081670b22d8
  is introduced by the new class (safe for upgrades).

Storage slots: 1 -> 1 (removed 1, added 1)
exit=1
```

`0x2016836a...` = `sn_keccak("owner")`，`0x23ec0bb4...` = `sn_keccak("admin")`。工具准确抓出「旧槽消失」的破坏性变更，退出码 1。

```bash
# 正确版 v2
cargo run -- diff artifacts/v1_upgradeable.contract_class.json artifacts/v2_good.contract_class.json
```

```
Upgrade check: COMPATIBLE (0 breaking, 0 warning, 3 info)

INFO
  [ABI_FUNCTION_ADDED] New ABI function `simple_wallet::ISimpleWallet::get_total_sent` is added (safe for upgrades).
  [ABI_FUNCTION_ADDED] New ABI function `simple_wallet::ISimpleWallet::version` is added (safe for upgrades).
  [STORAGE_SLOT_ADDED] New storage slot 0x3aa63466769cca3ef940da1cf27e5581066a8731ffc7d267313940a0267606b is introduced by the new class (safe for upgrades).

Storage slots: 1 -> 2 (removed 0, added 1)
ABI functions: 6 -> 8 (changed 0, removed 0, added 2)
exit=0
```

## 步骤 2：部署可升级 v1 并给它打钱

```bash
# 1) declare + deploy 可升级 v1（owner = mywallet）
sncast --account mywallet --wait declare --contract-name SimpleWallet --network sepolia   # class 0x054e2f3e...
sncast --account mywallet --wait deploy --class-hash 0x054e2f3ee9c9a075ada0021cc85bb7c4d8b8cd5bdd1c31b3209f618684fc9bf9 \
  --constructor-calldata @wallet01 --network sepolia
#   -> contract 0x0324169f565540344918c9fce9378425aaa77dee00a8e2c29cc1d1b9b9433d47  (@wallet-upg)

# 2) 给钱包合约 mint 500 mock，用于验证升级后状态保留
sncast --account mywallet --wait invoke --contract-address @mock --function mint --calldata @wallet-upg 500 0 --network sepolia
#   tx 0x06995122f3dac33b41393799abea86aa328fa972db2fe23b3d2ca717cc1d48ce
```

升级前状态：
- `get class-hash-at @wallet-upg` → `0x054e2f3e...`（v1）
- `get_owner()` → `0x63587baf...c15b`（mywallet）
- `token_balance(@mock)` → `500`

## 步骤 3：链上升级到 v2

```bash
# declare v2 class
sncast --account mywallet --wait declare --contract-name SimpleWallet --network sepolia   # class 0x02ad06f0...
#   tx 0x365e1884a76d1257eafc6bcfdfcde1301b31368696918f521979fff1534ed43

# 调 upgrade（仅 owner）
sncast --account mywallet --wait invoke --contract-address @wallet-upg --function upgrade \
  --calldata 0x2ad06f008329870ff0097249f396f30ef6188e51f841baab0ce117781f7340b --network sepolia
#   tx 0x0599ff58d93017b3a9813d2b518c8d1d801c76179bfc4f738ec00a97e6d1a3fe
```

升级后验证：

| 查询 | 结果 |
| --- | --- |
| `get class-hash-at @wallet-upg` | `0x02ad06f0...`（v2）✅ |
| `get_owner()` | `0x63587baf...c15b`（mywallet，**状态保留**）✅ |
| `version()` | `0x7632`（ASCII `'v2'`，新函数可用）✅ |
| `token_balance(@mock)` | **500**（升级前打的币还在）✅ |
| `get_total_sent()` | `0`（新存储槽默认值）✅ |

## 步骤 4：升级后新逻辑生效 + 权限验证

```bash
# owner 用 v2 的 send_token 给 wallet02 转 50 mock
sncast --account mywallet --wait invoke --contract-address @wallet-upg --function send_token \
  --calldata @mock @wallet02 50 0 --network sepolia
#   tx 0x063f438974b3742dc5d235af14213980e4f2511ff0729ab3b12fecf567be1087
```

- `get_total_sent()` → `50`（v2 新逻辑生效）✅
- `token_balance(@mock)` → `450`，`wallet02` mock 余额 → `205`（原 155 + 50）✅
- `get_owner()` 仍是 `mywallet` ✅

```bash
# 非 owner wallet02 试图 upgrade
sncast --account wallet02 invoke --contract-address @wallet-upg --function upgrade \
  --calldata 0x2ad06f008329870ff0097249f396f30ef6188e51f841baab0ce117781f7340b --network sepolia
#   -> Message("0x4f6e... ('Only owner can upgrade')")  ✅ 被拒绝
```

## 结论

- `SimpleWallet` 成功从 v1 原地升级到 v2：**合约地址不变、owner 和代币余额完整保留**，新函数与新存储立即生效。
- 升级前用 `upgrade-guard diff` 检查：破坏性改名（`owner` → `admin`）被 `STORAGE_SLOT_MISSING` 拦下（退出码 1），兼容的追加型 v2 被判定 COMPATIBLE（退出码 0）。
- 这正是 Starknet Seed Grant 项目的核心 demo：**工具在链下提前发现升级风险，合约在链上安全完成升级**。
