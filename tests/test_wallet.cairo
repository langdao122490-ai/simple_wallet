use simple_wallet::mock_token::{IERC20Dispatcher, IERC20DispatcherTrait};
use simple_wallet::{ISimpleWalletDispatcher, ISimpleWalletDispatcherTrait};
use snforge_std::{
    ContractClassTrait, DeclareResultTrait, declare, start_cheat_caller_address,
    stop_cheat_caller_address,
};
use starknet::{ContractAddress, SyscallResultTrait};

fn addr(name: felt252) -> ContractAddress {
    name.try_into().unwrap()
}

fn deploy_wallet(owner: ContractAddress) -> ISimpleWalletDispatcher {
    let contract = declare("SimpleWallet").unwrap_syscall().contract_class();
    let (contract_address, _) = contract.deploy(@array![owner.into()]).unwrap_syscall();
    ISimpleWalletDispatcher { contract_address }
}

fn deploy_token() -> IERC20Dispatcher {
    let contract = declare("MockToken").unwrap_syscall().contract_class();
    let (contract_address, _) = contract.deploy(@array![]).unwrap_syscall();
    IERC20Dispatcher { contract_address }
}

#[test]
fn test_owner_is_set_on_deploy() {
    let wallet = deploy_wallet(addr('owner'));
    assert(wallet.get_owner() == addr('owner'), 'Owner should be owner');
}

#[test]
fn test_owner_can_send_tokens() {
    let wallet = deploy_wallet(addr('owner'));
    let token = deploy_token();

    // Give the wallet 1000 tokens.
    token.mint(wallet.contract_address, 1_000);

    // Pretend the owner is the caller of the wallet.
    start_cheat_caller_address(wallet.contract_address, addr('owner'));
    wallet.send_token(token.contract_address, addr('recipient'), 400);
    stop_cheat_caller_address(wallet.contract_address);

    assert(wallet.token_balance(token.contract_address) == 600, 'Wallet balance should be 600');
    assert(token.balance_of(addr('recipient')) == 400, 'Recipient balance should be 400');
}

#[test]
fn test_transfer_ownership() {
    let wallet = deploy_wallet(addr('owner'));

    start_cheat_caller_address(wallet.contract_address, addr('owner'));
    wallet.transfer_ownership(addr('new_owner'));
    stop_cheat_caller_address(wallet.contract_address);

    assert(wallet.get_owner() == addr('new_owner'), 'Owner should be new_owner');
}

#[test]
#[should_panic(expected: 'Only owner can send')]
fn test_non_owner_cannot_send_tokens() {
    let wallet = deploy_wallet(addr('owner'));
    let token = deploy_token();
    token.mint(wallet.contract_address, 1_000);

    start_cheat_caller_address(wallet.contract_address, addr('attacker'));
    wallet.send_token(token.contract_address, addr('attacker'), 100);
    stop_cheat_caller_address(wallet.contract_address);
}

#[test]
#[should_panic(expected: 'Only owner can transfer')]
fn test_non_owner_cannot_transfer_ownership() {
    let wallet = deploy_wallet(addr('owner'));

    start_cheat_caller_address(wallet.contract_address, addr('attacker'));
    wallet.transfer_ownership(addr('attacker'));
    stop_cheat_caller_address(wallet.contract_address);
}

#[test]
#[should_panic(expected: 'Insufficient balance')]
fn test_cannot_send_more_than_balance() {
    let wallet = deploy_wallet(addr('owner'));
    let token = deploy_token();
    token.mint(wallet.contract_address, 100);

    start_cheat_caller_address(wallet.contract_address, addr('owner'));
    wallet.send_token(token.contract_address, addr('recipient'), 101);
    stop_cheat_caller_address(wallet.contract_address);
}

#[test]
fn test_v2_tracks_total_sent_and_version() {
    let wallet = deploy_wallet(addr('owner'));
    let token = deploy_token();
    token.mint(wallet.contract_address, 1_000);

    assert(wallet.version() == 'v2', 'Version should be v2');
    assert(wallet.get_total_sent() == 0, 'Total sent should start at 0');

    start_cheat_caller_address(wallet.contract_address, addr('owner'));
    wallet.send_token(token.contract_address, addr('recipient'), 400);
    stop_cheat_caller_address(wallet.contract_address);

    assert(wallet.get_total_sent() == 400, 'Total sent should be 400');
}

#[test]
#[should_panic(expected: 'Amount is zero')]
fn test_cannot_send_zero_amount() {
    let wallet = deploy_wallet(addr('owner'));
    let token = deploy_token();

    start_cheat_caller_address(wallet.contract_address, addr('owner'));
    wallet.send_token(token.contract_address, addr('recipient'), 0);
    stop_cheat_caller_address(wallet.contract_address);
}
