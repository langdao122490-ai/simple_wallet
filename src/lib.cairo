//! A tiny Starknet wallet contract (v1, upgradeable).
//!
//! The wallet is owned by one account. The owner can send ERC20 tokens that
//! the wallet holds, hand ownership over to another address, and upgrade the
//! contract class in place (`replace_class_syscall`).
//! Anyone can read the owner and token balances (view functions).
//!
//! `mock_token` is a minimal ERC20 used for tests and local demos.

pub mod mock_token;

use starknet::{ClassHash, ContractAddress};

/// Public interface of the wallet (generates the ABI and the Dispatcher).
#[starknet::interface]
pub trait ISimpleWallet<TContractState> {
    /// Returns the current owner of the wallet.
    fn get_owner(self: @TContractState) -> ContractAddress;

    /// Transfers ownership of the wallet to `new_owner`. Only the owner can call it.
    fn transfer_ownership(ref self: TContractState, new_owner: ContractAddress);

    /// Sends `amount` of the ERC20 at `token` to `recipient`. Only the owner can call it.
    fn send_token(
        ref self: TContractState,
        token: ContractAddress,
        recipient: ContractAddress,
        amount: u256,
    );

    /// Returns how much of the ERC20 at `token` this wallet currently holds.
    fn token_balance(self: @TContractState, token: ContractAddress) -> u256;

    /// Replaces the contract class in place. Only the owner can call it.
    /// Storage (owner, balances, ...) is preserved by the upgrade.
    fn upgrade(ref self: TContractState, new_class_hash: ClassHash);

    /// Returns the total amount of tokens sent through `send_token` (added in v2).
    fn get_total_sent(self: @TContractState) -> u256;

    /// Returns the contract version short string (added in v2).
    fn version(self: @TContractState) -> felt252;
}

#[starknet::contract]
mod SimpleWallet {
    use core::num::traits::Zero;
    use super::mock_token::{IERC20Dispatcher, IERC20DispatcherTrait};
    use starknet::storage::{StoragePointerReadAccess, StoragePointerWriteAccess};
    use starknet::syscalls::replace_class_syscall;
    use starknet::{ClassHash, ContractAddress, get_caller_address, get_contract_address};

    /// On-chain state. `owner` lives at slot sn_keccak("owner").
    /// v2 only APPENDS `total_sent` at a new slot, so the v1 layout stays valid.
    #[storage]
    struct Storage {
        owner: ContractAddress,
        total_sent: u256,
    }

    /// All events emitted by the wallet.
    #[event]
    #[derive(Drop, starknet::Event)]
    enum Event {
        OwnershipTransferred: OwnershipTransferred,
        TokensSent: TokensSent,
        Upgraded: Upgraded,
    }

    #[derive(Drop, starknet::Event)]
    struct OwnershipTransferred {
        #[key]
        previous_owner: ContractAddress,
        #[key]
        new_owner: ContractAddress,
    }

    #[derive(Drop, starknet::Event)]
    struct TokensSent {
        #[key]
        token: ContractAddress,
        #[key]
        recipient: ContractAddress,
        amount: u256,
    }

    #[derive(Drop, starknet::Event)]
    struct Upgraded {
        #[key]
        new_class_hash: ClassHash,
    }

    /// Runs once at deployment. `owner` comes from the deploy calldata.
    #[constructor]
    fn constructor(ref self: ContractState, owner: ContractAddress) {
        assert(!owner.is_zero(), 'Owner is zero');
        self.owner.write(owner);
    }

    #[abi(embed_v0)]
    impl SimpleWalletImpl of super::ISimpleWallet<ContractState> {
        fn get_owner(self: @ContractState) -> ContractAddress {
            self.owner.read()
        }

        fn transfer_ownership(ref self: ContractState, new_owner: ContractAddress) {
            let caller = get_caller_address();
            let previous_owner = self.owner.read();
            assert(caller == previous_owner, 'Only owner can transfer');
            assert(!new_owner.is_zero(), 'New owner is zero');

            self.owner.write(new_owner);
            self
                .emit(
                    Event::OwnershipTransferred(
                        OwnershipTransferred { previous_owner, new_owner },
                    ),
                );
        }

        fn send_token(
            ref self: ContractState,
            token: ContractAddress,
            recipient: ContractAddress,
            amount: u256,
        ) {
            let caller = get_caller_address();
            let owner = self.owner.read();
            assert(caller == owner, 'Only owner can send');
            assert(!recipient.is_zero(), 'Recipient is zero');
            assert(amount != 0, 'Amount is zero');

            // Build a typed handle to the token contract and call it.
            let erc20 = IERC20Dispatcher { contract_address: token };
            let success = erc20.transfer(recipient, amount);
            assert(success, 'Token transfer failed');

            // v2: track how much was sent in total (new storage slot, starts at 0
            // on a contract that was upgraded from v1).
            self.total_sent.write(self.total_sent.read() + amount);

            self.emit(Event::TokensSent(TokensSent { token, recipient, amount }));
        }

        fn token_balance(self: @ContractState, token: ContractAddress) -> u256 {
            let erc20 = IERC20Dispatcher { contract_address: token };
            // `get_contract_address()` is this wallet's own address.
            erc20.balance_of(get_contract_address())
        }

        fn upgrade(ref self: ContractState, new_class_hash: ClassHash) {
            let caller = get_caller_address();
            let owner = self.owner.read();
            assert(caller == owner, 'Only owner can upgrade');
            assert(!new_class_hash.is_zero(), 'Class hash is zero');

            // Starknet's native upgrade: swap this contract's class hash in place.
            // Storage stays untouched, so the new class must keep a compatible layout.
            replace_class_syscall(new_class_hash).unwrap();

            self.emit(Event::Upgraded(Upgraded { new_class_hash }));
        }

        // ---- Added in v2 -------------------------------------------------

        fn get_total_sent(self: @ContractState) -> u256 {
            self.total_sent.read()
        }

        fn version(self: @ContractState) -> felt252 {
            'v2'
        }
    }
}
