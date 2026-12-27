# Simple Wallet（Cairo 教学项目）

一个最小可用的 Starknet 钱包合约：**一个 owner 拥有钱包，只有 owner 能把钱包里的 ERC20 代币转出去，并能把所有权转给别人**。附带一个最小 ERC20（`MockToken`）和 7 个 snforge 测试。

> 说明：这是「持有代币的钱包合约」（vault 型），不是 Starknet 原生账户合约（`__validate__` / `__execute__` 那套账户抽象）。原生账户钱包是下一步的进阶项目。

## 目录结构

```
simple_wallet/
├── Scarb.toml
├── src/
│   ├── lib.cairo          # 钱包合约 SimpleWallet + 接口 ISimpleWallet
│   └── mock_token.cairo   # 最小 ERC20（测试/演示用，别上主网）
└── tests/
    └── test_wallet.cairo  # 7 个测试
```

## 运行

需要 WSL 里的 Starknet 工具链（`snforge`）：

```bash
wsl -d Ubuntu-26.04
cd "/mnt/c/Users/nagit/Documents/默认项目/simple_wallet"
snforge test
```

Windows 侧只想检查语法可以 `cd simple_wallet; scarb build`（不要跑 `scarb test`，`snforge` 只在 WSL 里）。

## 合约在做什么

| 函数 | 类型 | 作用 |
| --- | --- | --- |
| `constructor(owner)` | 构造函数 | 部署时把 `owner` 写入 storage（检查非零） |
| `get_owner()` | view（`@` 快照） | 返回当前 owner |
| `transfer_ownership(new_owner)` | external（`ref`） | 仅 owner 可调用；改 owner 并发事件 |
| `send_token(token, recipient, amount)` | external | 仅 owner 可调用；调用 ERC20 的 `transfer` 把钱包里的代币转给 recipient，并发事件 |
| `token_balance(token)` | view | 查询钱包在某个 ERC20 里的余额 |

## 逐块讲解（Cairo vs Rust）

### 1. 接口 trait：`#[starknet::interface]`

```cairo
#[starknet::interface]
pub trait ISimpleWallet<TContractState> {
    fn get_owner(self: @TContractState) -> ContractAddress;
    fn send_token(ref self: TContractState, token: ContractAddress, recipient: ContractAddress, amount: u256);
}
```

- `self: @TContractState` = Rust 的 `&self`，只读快照 → ABI 里是 **view**
- `ref self: TContractState` = Rust 的 `&mut self` → ABI 里是 **external**
- 编译器会为每个接口自动生成 `ISimpleWalletDispatcher` / `ISimpleWalletDispatcherTrait`，用来在别的合约或测试里调用它
- 对应 Rust 的 `trait`，但多了泛型状态参数 `TContractState` 和 Starknet 属性宏

### 2. 合约模块、存储、事件

```cairo
#[starknet::contract]
mod SimpleWallet {
    use core::num::traits::Zero;                       // 提供 .is_zero()
    use starknet::storage::{StoragePointerReadAccess, StoragePointerWriteAccess};

    #[storage]
    struct Storage {
        owner: ContractAddress,                        // 槽位 = sn_keccak("owner")
    }

    #[event]
    #[derive(Drop, starknet::Event)]
    enum Event {
        OwnershipTransferred: OwnershipTransferred,
        TokensSent: TokensSent,
    }

    #[derive(Drop, starknet::Event)]
    struct OwnershipTransferred {
        #[key] previous_owner: ContractAddress,
        #[key] new_owner: ContractAddress,
    }
}
```

- `#[storage] struct Storage` = 链上持久化状态；每个字段一个槽（`sn_keccak(变量名)`），**变量名不能随便改**（改了就是另一个槽）
- `.read()` / `.write()` 来自引入的两个 trait：`StoragePointerReadAccess` / `StoragePointerWriteAccess`，不 `use` 就没有这两个方法
- 事件：`#[event] enum Event` 列出所有事件，每个事件是一个 `#[derive(Drop, starknet::Event)]` 的 struct
- `#[key]` 标记的字段会进事件的 topics（方便链下按 key 过滤），其余字段进 data
- 发出事件：`self.emit(Event::TokensSent(TokensSent { token, recipient, amount }))`

### 3. 构造函数

```cairo
#[constructor]
fn constructor(ref self: ContractState, owner: ContractAddress) {
    assert(!owner.is_zero(), 'Owner is zero');
    self.owner.write(owner);
}
```

部署时执行一次，参数来自部署 calldata（测试里是 `array![owner.into()]`）。

### 4. 实现接口并暴露 ABI：`#[abi(embed_v0)]`

```cairo
#[abi(embed_v0)]
impl SimpleWalletImpl of super::ISimpleWallet<ContractState> {
    fn get_owner(self: @ContractState) -> ContractAddress {
        self.owner.read()
    }
    ...
}
```

- `impl <名字> of <Trait><<类型>>` = Rust 的 `impl Trait for Type`，但必须给 impl 起名字
- `#[abi(embed_v0)]` 把 impl 里的函数注册成合约入口点；少了它，编译能过、调用报 `ENTRYPOINT_NOT_FOUND`

### 5. 访问控制 + 事件

```cairo
let caller = get_caller_address();          // 谁在调用这个函数
let owner = self.owner.read();
assert(caller == owner, 'Only owner can send');

self.owner.write(new_owner);
self.emit(Event::OwnershipTransferred(OwnershipTransferred { previous_owner, new_owner }));
```

`get_caller_address()` 在测试里默认是 0 地址，需要用 `start_cheat_caller_address(contract, addr)` 模拟某个调用者。

### 6. 跨合约调用：Dispatcher

```cairo
use super::mock_token::{IERC20Dispatcher, IERC20DispatcherTrait};

let erc20 = IERC20Dispatcher { contract_address: token };
let success = erc20.transfer(recipient, amount);   // 调用 token 合约的 transfer
assert(success, 'Token transfer failed');
```

- 把目标合约地址塞进 `IERC20Dispatcher`，就能像调用普通对象一样调用它
- 必须把 `IERC20DispatcherTrait` 也 `use` 进来，才有 `.transfer()` / `.balance_of()` 方法
- `get_contract_address()` 返回当前合约自己的地址（查自己的余额时用）

### 7. `Map` 存储（`mock_token.cairo`）

```cairo
use starknet::storage::{Map, StoragePathEntry, StoragePointerReadAccess, StoragePointerWriteAccess};

#[storage]
struct Storage {
    balances: Map<ContractAddress, u256>,
    total_supply: u256,
}

let balance = self.balances.entry(account).read();
self.balances.entry(account).write(balance + amount);
```

Cairo 没有 Rust 的 `HashMap` 接口，合约存储里用 `Map<K, V>` + `.entry(key).read()/.write()`。

### 8. 一个容易踩的坑：`assert` vs `assert!`

在本项目使用的 Cairo 2.22 里：

- `assert(cond, 'short message')` —— 普通函数，消息是单引号短字符串（`felt252`，≤31 字节）
- `assert!(cond, "format {}", args)` —— 宏，格式串必须是**双引号字符串字面量**（`ByteArray`）

写 `assert!(cond, 'msg')` 会报 `Format string argument must be a string literal`。本项目统一用 `assert(cond, 'msg')`，所以测试里可以 `#[should_panic(expected: 'Only owner can send')]` 精确匹配。

### 9. 测试怎么写（`tests/test_wallet.cairo`）

```cairo
fn deploy_wallet(owner: ContractAddress) -> ISimpleWalletDispatcher {
    let contract = declare("SimpleWallet").unwrap_syscall().contract_class();
    let (contract_address, _) = contract.deploy(@array![owner.into()]).unwrap_syscall();
    ISimpleWalletDispatcher { contract_address }
}

#[test]
fn test_owner_can_send_tokens() {
    let wallet = deploy_wallet(addr('owner'));
    let token = deploy_token();
    token.mint(wallet.contract_address, 1_000);              // 给钱包打钱

    start_cheat_caller_address(wallet.contract_address, addr('owner'));
    wallet.send_token(token.contract_address, addr('recipient'), 400);
    stop_cheat_caller_address(wallet.contract_address);

    assert(wallet.token_balance(token.contract_address) == 600, '...');
    assert(token.balance_of(addr('recipient')) == 400, '...');
}
```

- `declare("SimpleWallet")` → `.contract_class()` → `.deploy(@constructor_calldata)` 相当于 `new`
- `#[should_panic(expected: '...')]` 断言会 panic 且消息匹配
- 7 个测试覆盖：owner 初始化、owner 转账、所有权转移、非 owner 被拒（两个函数）、余额不足、金额为 0

## 练习题（由易到难）

1. **加一个 `is_owner(who: ContractAddress) -> bool` view 函数**（练接口 + 实现同步改）
2. **两步所有权转移**：加 `pending_owner` 存储、`transfer_ownership` 只记录提名、`accept_ownership` 由被提名人确认；补测试（练存储、访问控制、事件）
3. **批量转账** `send_many(token, recipients: Span<ContractAddress>, amounts: Span<u256>)`，长度不一致要 panic（练 `Span`、循环）
4. **给钱包加 `upgrade(new_class_hash)`**：仅 owner 可调用 `replace_class_syscall`，然后做 v2 并改个存储变量名，用 `starknet-upgrade-guard` 检查它会报 `STORAGE_SLOT_MISSING`（打通你的 Seed Grant 项目）
5. **补全 ERC20**：给 `MockToken` 加 `approve` / `allowance` / `transfer_from`（练嵌套 `Map`、授权语义）
6. **事件测试**：用 `snforge_std::spy_events` 断言 `TokensSent` 的 key 和 data 正确（练事件主题）
