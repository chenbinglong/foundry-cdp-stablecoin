// SPDX-License-Identifier: MIT

pragma solidity ^0.8.19;

import {
    ERC20Burnable,
    ERC20
} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Burnable.sol";

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
/*
 *  @title DecentralizedStableCoin
 *  @author binjack
 *  Collateral: Exogenous
 *  Minting (Stability Mechanism): Decentralized (Algorithmic)
 *  Value (Relative Stability): Anchored (Pegged to USD)
 *  Collateral Type: Crypto
 *  This is the contract meant to be owned by DSCEngine. It is an ERC20 token that can be minted and burned by the DSCEngine smart contract.
 */
contract DecentralizedStableCoin is ERC20Burnable, Ownable {
    //ERC20Burnable 支持销毁代币，ERC20 默认没有 burn
    //DecentralizedStableCoin 只负责资产的mint和burn，不关系抵押、价格、清算、业务流程
    //DSCEngine 负责所有业务和风控逻辑/决定什么时候mint、能mint多少、什么时候burn、谁被清算
    // DSC 是“钱”，DSCEngine 是“银行规则”。

    error DecentralizedStableCoin_MustBeMoreThanZero();
    error DecentralizedStableCoin_BurnAmountExceedBalance();
    error DecentralizedStableCoin_NotZeroAddress();

    constructor() ERC20("DecentralizedStableCoin", "DSC") Ownable(msg.sender) {
        // _owner 就是我们传入的地址 也就是dscEngine
        //onlyOwner 就是在检查_owner 是不是 等于msg.sender
    }

    function burn(uint256 _amount) public override onlyOwner {
        //onlyOwner → 只有 DSCEngine 能调用
        uint256 balance = balanceOf(msg.sender);

        if (_amount <= 0) {
            revert DecentralizedStableCoin_MustBeMoreThanZero();
        }

        if (balance < _amount) {
            revert DecentralizedStableCoin_BurnAmountExceedBalance();
        }

        super.burn(_amount);
    }

    function mint(
        address _to,
        uint256 _amount
    ) external onlyOwner returns (bool) {
        //onlyOwner → 只有 DSCEngine 能调用
        if (_to == address(0)) {
            revert DecentralizedStableCoin_NotZeroAddress();
        }

        if (_amount <= 0) {
            revert DecentralizedStableCoin_MustBeMoreThanZero();
        }

        _mint(_to, _amount);
        return true;
    }
}
