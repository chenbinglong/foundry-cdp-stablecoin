// SPDX-License-Identifier: MIT
// 这个处理程序缩小我们调用的方式
// 这个程序将设置我们的代码、设置我们的合约、以便我们不会浪费运行

pragma solidity ^0.8.19;

import {Test} from "forge-std/Test.sol";
import {DecentralizedStableCoin} from "src/DecentralizedStableCoin.sol";
import {DSCEngine} from "src/DSCEngine.sol";
import {ERC20Mock} from "../mocks/ERC20Mock.sol";
import {MockV3Aggregator} from "../mocks/MockV3Aggregator.sol";

contract Handler is Test {
    DSCEngine dsce;
    DecentralizedStableCoin dsc;

    ERC20Mock weth;
    ERC20Mock wbtc;

    uint256 MAX_DEPOSIT_SIZE = type(uint96).max;

    //调用次数
    uint256 public timesMintIsCalled;

    address[] public userWithCollateralDeposited;

    MockV3Aggregator public ethUsdPriceFeed;

    constructor(DSCEngine _engine, DecentralizedStableCoin _dsc) {
        dsce = _engine;
        dsc = _dsc;

        address[] memory collateralTokens = dsce.getCollateralTokens();
        weth = ERC20Mock(collateralTokens[0]);
        wbtc = ERC20Mock(collateralTokens[1]);

        ethUsdPriceFeed = MockV3Aggregator(
            dsce.getCollateralTokenPriceFeed(address(weth))
        );
    }

    /**
     * 抵押物充值
     */
    function depositCollateral(
        uint256 collateralSeed,
        uint256 amountCollateral
    ) public {
        ERC20Mock collateral = _getCollateralFromSeed(collateralSeed);
        // ERC20InsufficientAllowance = 授权额度（allowance）不够，transferFrom 被拒绝

        // 1️⃣ 限制 fuzz 范围（防 0 / 超大）
        amountCollateral = bound(amountCollateral, 1, MAX_DEPOSIT_SIZE);

        // 加上 vm.startPrank(msg.sender) 后
        // Foundry 会把 后续所有 external call 的 msg.sender 都改成同一个地址。
        vm.startPrank(msg.sender);
        // // 2️⃣ 给 msg.sender 发钱
        collateral.mint(msg.sender, amountCollateral);
        // // 3️⃣ approve
        collateral.approve(address(dsce), amountCollateral);

        // 4️⃣ 调用协议
        dsce.depositCollateral(address(collateral), amountCollateral);
        vm.stopPrank();
        userWithCollateralDeposited.push(msg.sender);
    }

    /**
     * 赎回抵押物
     */
    function redeemCollateral(
        uint256 collateralSeed,
        uint256 amountCollateral
    ) public {
        ERC20Mock collateral = _getCollateralFromSeed(collateralSeed);

        //只能赎回在系统中的最大值
        uint256 maxCollateralToRedeem = dsce.getCollateralBalanceOfUser(
            msg.sender,
            address(collateral)
        );

        //限制 fuzz 范围（防 0 / 超大）
        amountCollateral = bound(amountCollateral, 0, maxCollateralToRedeem);
        if (amountCollateral == 0) {
            return;
        }
        vm.startPrank(msg.sender);

        dsce.redeemCollateral(address(collateral), amountCollateral);
        vm.stopPrank();
    }

    /**
     * 铸造代币DSC : 用户“累计最多能 mint 的 DSC 总量” = collateralValueInUsd / 2 = 抵押物的一半
     */
    function mintDsc(uint256 amount, uint256 addressSeed) public {
        if (userWithCollateralDeposited.length == 0) {
            return;
        }
        //如果不使用userWithCollateralDeposited的话，导致使用的msg.sender是随机的，这个随机的用户就可能存在美元抵押过物品
        address sender = userWithCollateralDeposited[
            addressSeed % userWithCollateralDeposited.length
        ];
        //两个账本信息
        // 1 DSC ≡ 1 USD
        //已 mint 的 DSC 数量，抵押物的 USD 价值
        (uint256 totalDscMinted, uint256 collateralValueInUsd) = dsce
            .getAccountInfomation(sender);

        //铸造的代币数量必须是抵押物的一半
        uint256 maxAllowedDsc = collateralValueInUsd / 2;
        if (totalDscMinted >= maxAllowedDsc) {
            return;
        }
        uint256 maxDscToMint = maxAllowedDsc - totalDscMinted;
        ////限制 fuzz 范围（防 0 / 超大）
        amount = bound(amount, 0, maxDscToMint);
        if (amount <= 0) {
            return;
        }

        vm.startPrank(sender);
        dsce.mintDsc(amount);
        vm.stopPrank();
        timesMintIsCalled++;
    }

    // function updateCollateralPrice(uint96 newPrice) public {
    //     //价格跌太快导致协议奔溃了 影响suit测试
    //     int256 newPriceInt = int256(int(newPrice));
    //     //更新价格
    //     ethUsdPriceFeed.updateAnswer(newPriceInt);
    // }

    function _getCollateralFromSeed(
        uint256 collateralSeed
    ) private view returns (ERC20Mock) {
        if (collateralSeed % 2 == 0) {
            return weth;
        }
        return wbtc;
    }
}
