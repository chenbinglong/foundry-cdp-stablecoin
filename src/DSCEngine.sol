// SPDX-License-Identifier: MIT

pragma solidity ^0.8.19;

import {
    AggregatorV3Interface
} from "@chainlink/contracts/src/v0.8/interfaces/AggregatorV3Interface.sol";
import {DecentralizedStableCoin} from "./DecentralizedStableCoin.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {
    ReentrancyGuard
} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {OracleLib} from "./libraries/OracleLib.sol";
/*
 * @title DSCEngine
 * @author binjack
 * The system is designed to be as minimal as possible, and have the tokens maintain a 1 token == $1 peg.
 * This stablecoin has the properties:
 * - Exogenous Collateral (外部抵押物)
 * - Dollar Pegged (美元锚定)
 * - Algoritmically Stable (算法稳定)
 * It is similar to DAI if DAI had no goverance, no fees, ans was only backed by WETH and WBTC
 * @notice This contract is the core of the DSC system. It handles all the logic for mining and redeeming DSC, as well
 as depositing & withdrawing collateral
 * @notice This contract is VERY loosely based on the markerDao DSS(DAI) system
 */
contract DSCEngine is ReentrancyGuard {
    ///////////////////
    // Errors
    ///////////////////
    //DSCEngine：规则（判断、控制、纠错）
    error DSCEngine__NeedsMoreThanZero();
    error DSCEngine__TokenNotAllowed(address token);
    error DSCEngine__TokenAddressesAndPriceFeedAddressesAmountsDontMatch();
    error DSCEngine__TransferFailed();
    error DSCEngine__MintFailed();
    error DSCEngine__BreaksHealthFactor(uint256 userHealthFactor);
    error DSCEngine__HealthFactorOk();
    error DSCEngine__HealthFactorNotImproved();

    ///////////////////
    // Type
    ///////////////////
    using OracleLib for AggregatorV3Interface;

    ///////////////////
    // State Variables
    ///////////////////
    DecentralizedStableCoin private immutable i_dsc;

    //// This means you need to be 200% over-collateralized  清算因子
    // 只认可你抵押物价值的 50%。风控折扣即使你抵押了 $100，系统也只“敢”把其中的 $50 当成安全值。
    // 留 50% 缓冲，防止价格波动
    // LIQUIDATION_THRESHOLD 决定“系统有多保守”，
    //Health Factor 决定“你现在是不是在悬崖边上”。
    uint256 private constant LIQUIDATION_THRESHOLD = 50;
    //清算的奖励
    uint256 LIQUIDATION_BONUS = 10;
    //只是为了让 50 / 100 = 0.5  避免小数，用整数算
    uint256 private constant LIQUIDATION_PRECISION = 100;
    //Health Factor 的精度是 18 位小数
    //Health Factor = 1e18  → 刚好安全 。 Health Factor < 1e18 → 不安全，可清算
    uint256 private constant MIN_HEALTH_FACTOR = 1e18;

    uint256 private constant ADDITIONAL_FEED_PRECISION = 1e10;
    uint256 private constant PRECISION = 1e18;

    //抵押物->价格
    //Mapping of token address to price feed address
    mapping(address collateralToken => address priceFeed) private s_priceFeeds;
    // 抵押物帐本
    mapping(address user => mapping(address collateralToken => uint256 amount))
        private s_collateralDesposited;
    //负债帐本
    mapping(address user => uint256 amount) private s_DSCMinted;
    //支持的抵押物token地址
    address[] private s_collateralTokens;

    ///////////////////
    // Events
    ///////////////////
    event CollatoralDeposited(
        address indexed user,
        address indexed token,
        uint256 indexed amount
    );

    event CollateralRedeemed(
        address indexed from,
        address indexed to,
        address indexed token,
        uint256 amountCollateral
    );

    ///////////////////
    // Modifiers
    ///////////////////
    modifier moreThanZero(uint256 amount) {
        //防止： 存 0、刷事件、奇怪的边界行为
        if (amount <= 0) revert DSCEngine__NeedsMoreThanZero();
        _;
    }

    modifier isAllowedToken(address token) {
        //把垃圾资产、恶意 token挡在系统外
        if (s_priceFeeds[token] == address(0)) {
            revert DSCEngine__TokenNotAllowed(token);
        }
        _;
    }

    ///////////////////
    // Functions
    ///////////////////
    constructor(
        address[] memory tokenAddresses,
        address[] memory priceFeedAddresses,
        address dscAddress
    ) {
        if (tokenAddresses.length != priceFeedAddresses.length) {
            revert DSCEngine__TokenAddressesAndPriceFeedAddressesAmountsDontMatch();
        }

        for (uint256 i = 0; i < tokenAddresses.length; i++) {
            //协议只承认“我知道价格的资产”
            s_priceFeeds[tokenAddresses[i]] = priceFeedAddresses[i];
            s_collateralTokens.push(tokenAddresses[i]);
        }

        //代币
        i_dsc = DecentralizedStableCoin(dscAddress);
    }

    /**
     * @param collateralTokenAddress The address of the token to deposit as collateral
     * @param amountCollateral The amount of collateral to deposit
     * @param amountDscToMint The amount of decentralized stablecoin to mint
     * @notice This function will deposit your collateral and mint DSC in ont transaction
     */
    function depositCollateralAndMintDsc(
        address collateralTokenAddress,
        uint256 amountCollateral,
        uint256 amountDscToMint
    ) external {
        depositCollateral(collateralTokenAddress, amountCollateral);
        mintDsc(amountDscToMint);
    }

    /**
     * 用户进入协议的第一步： 没抵押 → 什么都不能干.  抵押是负债的前提
     * NOTES: nonReentrant 重入攻击时整个WEB3中最常见的攻击之一。会多消耗gas但是同时是安全的
     * CEI（Checks → Effects → Interactions）
     * Checks（已经由 modifier 完成）
     */
    function depositCollateral(
        address collateralTokenAddress,
        uint256 amountCollateral
    )
        public
        isAllowedToken(collateralTokenAddress)
        moreThanZero(amountCollateral)
        nonReentrant
    {
        // Effects（更新系统账本）： 核心的账本: 谁->存了->什么token ->多少
        s_collateralDesposited[msg.sender][
            collateralTokenAddress
        ] += amountCollateral;
        emit CollatoralDeposited(
            msg.sender,
            collateralTokenAddress,
            amountCollateral
        );

        // Interactions（真正转币）: 把用户的代币转移给当前合约(用户必须提前 approve.否则当前合约没有权限操作的)
        bool success = IERC20(collateralTokenAddress).transferFrom(
            msg.sender,
            address(this),
            amountCollateral
        );
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
    }

    /*
     * @param tokenCollateralAddress: The ERC20 token address of the collateral you're withdrawing
     * @param amountCollateral: The amount of collateral you're withdrawing
     * @param amountDscToBurn: The amount of DSC you want to burn
     * @notice This function will withdraw your collateral and burn DSC in one transaction
     */
    function redeemCollateralForDsc(
        address tokenCollateralAddress,
        uint256 amountCollateral,
        uint256 amountDscToBurn
    ) external {
        burnDsc(amountDscToBurn);
        redeemCollateral(tokenCollateralAddress, amountCollateral);
    }

    //只取抵押，不 burn

    /**
     * 用户存过抵押 → 现在想取出来,但是不能让他取完之后爆仓（Health Factor < 1）
     */
    function redeemCollateral(
        address tokenCollateralAddress,
        uint256 amountCollateral
    ) public moreThanZero(amountCollateral) nonReentrant {
        // health factor
        // 你取完之后，如果仓位不安全 → 整笔交易回滚
        _redeemCollateral(
            tokenCollateralAddress,
            amountCollateral,
            msg.sender,
            msg.sender
        );
        _revertIfHealthFactorIsBroken(msg.sender);
    }

    /**
     * mint = 增加系统负债，这是稳定币系统里最危险的动作
     * mintDsc 的本质不是“发钱”，而是“在严格风控下，允许你增加一部分债务”。
     * 在 mint DSC 之前，，系统会假设“只认可你抵押物的一部分（折扣后）”，如果在这种保守估计下，你的抵押仍然 ≥ 你的负债，才允许你继续 mint。
     */
    function mintDsc(
        uint256 amountDscToMint
    ) public moreThanZero(amountDscToMint) nonReentrant {
        s_DSCMinted[msg.sender] += amountDscToMint;
        // Health Factor = 你的抵押，是否还能“罩得住”你现在欠的 DSC
        // 这一步是核心
        _revertIfHealthFactorIsBroken(msg.sender);

        bool minted = i_dsc.mint(msg.sender, amountDscToMint);
        //铸造失败
        if (!minted) {
            revert DSCEngine__MintFailed();
        }
    }

    /**
     * 只销毁不动抵押. burn后:每 1 个 DSC 背后的抵押支撑变更强了（更安全了）
     * 还钱（销毁 DSC）
     */
    function burnDsc(
        uint256 amountDscToBurn
    ) public moreThanZero(amountDscToBurn) {
        _burnDsc(amountDscToBurn, msg.sender, msg.sender);
        // 理论上不会失败 (抵押物品不变销毁DSC 正常都是ok的)
        _revertIfHealthFactorIsBroken(msg.sender);
    }

    //被动清算
    // 清算 burn 掉的是“系统里的债务”， 必须保证 Σ(collateral value) ≥ Σ(DSC supply)
    /**
     * @param collateralTokenAddress The Erc20 collateral addresss to liquidate from the user
     * @param user The user who has broken the health factor. their _healthFactor shoule be below MIN_HEALTH_FACTOR
     * @param debtToCover The amount of DSC you want to  burn to improve the users health factor
     * @notice You can partially liquidate user
     * @notice You will get a liquidation bonus for taking the users funds
     * @notice This function working assumes the protocol will be roughly 200% overcollateralized in order for this to work
     * @notice A known bug would be if the protocl were 100% or less collateralized, then we wouldn't be able to incentive the liquidators
     * Follows CEI: checks, Effects,Interactions
     */
    function liquidate(
        address collateralTokenAddress, //抵押物token
        address user, //被还债的人
        uint256 debtToCover //债务金额: X 美元的 DSC
    )
        external
        isAllowedToken(collateralTokenAddress)
        moreThanZero(debtToCover)
        nonReentrant
    {
        //清算 = 当某个用户仓位不安全时，允许“第三方”出手：
        //帮他还一部分债（烧掉 DSC）-> 拿走他更多价值的抵押品 ->作为奖励，清算人赚钱 ->协议恢复安全
        uint256 startingUserHealthFactor = _healthFactor(user);
        if (startingUserHealthFactor >= MIN_HEALTH_FACTOR) {
            //安全的不需要清算
            revert DSCEngine__HealthFactorOk();
        }

        //清算的token数量
        // 算出「这些债值多少抵押品」
        // $ 100 of DSC == ??? ETH
        // X 美元的 DSC，相当于多少 ETH / WBTC？ - 就是算出还值多少抵押物
        uint256 tokenAmountFromDebtCovered = getTokenAmountFromUsd(
            collateralTokenAddress,
            debtToCover
        );

        //清算奖励的TOKEN -> 给出奖励的抵押
        uint256 bonusCollateral = (tokenAmountFromDebtCovered *
            LIQUIDATION_BONUS) / LIQUIDATION_PRECISION;

        //清算人得到的token数量 -> 就是抵押物=token
        uint256 totalCollateralRedeemed = tokenAmountFromDebtCovered +
            bonusCollateral;

        // user减少抵押物，并且抵押物转给msg.sender(to地址)
        // // 从 user 那里拿抵押
        _redeemCollateral(
            collateralTokenAddress,
            totalCollateralRedeemed,
            user,
            msg.sender
        );
        //被清算人需要销毁的DSC
        // 用清算人的 DSC 还 user 的债.支付的人就是清算人
        _burnDsc(debtToCover, user, msg.sender);

        uint256 endingUserHealthFactor = _healthFactor(user);
        if (endingUserHealthFactor <= startingUserHealthFactor) {
            revert DSCEngine__HealthFactorNotImproved();
        }

        //自己帮别人清算后自己是否触发了安全标准
        _revertIfHealthFactorIsBroken(msg.sender);
    }

    //健康指标
    function getHealthFactor() external view {}

    ///////////////////
    // Private Functions
    ///////////////////

    function _burnDsc(
        uint256 amountDscToBurn,
        address onBehalfOf,
        address dscFrom
    ) private {
        s_DSCMinted[onBehalfOf] -= amountDscToBurn;

        bool success = i_dsc.transferFrom(
            dscFrom,
            address(this),
            amountDscToBurn
        );
        if (!success) {
            revert DSCEngine__TransferFailed();
        }

        i_dsc.burn(amountDscToBurn);
    }

    function _redeemCollateral(
        address tokenCollateralAddress,
        uint256 amountCollateral,
        address from,
        address to
    ) private {
        ////Solidity ≥0.8 用户余额不够会自动revert
        //from 减少 tokenCollateralAddress地址 amountCollateral个
        s_collateralDesposited[from][
            tokenCollateralAddress
        ] -= amountCollateral;
        emit CollateralRedeemed(
            from,
            to,
            tokenCollateralAddress,
            amountCollateral
        );

        bool success = IERC20(tokenCollateralAddress).transfer(
            to,
            amountCollateral
        );

        if (!success) {
            revert DSCEngine__TransferFailed();
        }
    }

    //////////////////////////////
    // Private & Internal View & Pure Functions
    //////////////////////////////

    /**
     * 获取账本信息(负债、抵押两个账本)
     */
    function _getAccountInformation(
        address user
    )
        private
        view
        returns (uint256 totalDscMinted, uint256 collateralValueInUsd)
    {
        totalDscMinted = s_DSCMinted[user];
        collateralValueInUsd = getAccountCollateralValue(user);
    }

    /**
     * 计算风险指标: 低于1进行清算
     */
    function _healthFactor(address user) private view returns (uint256) {
        //当前用户的账本信息(负债账本、抵押物账本)
        (
            uint256 totalDscMinted,
            uint256 collateralValueInUsd
        ) = _getAccountInformation(user);
        //计算抵押物和负债之间的关系
        return _calculateHealthFactor(totalDscMinted, collateralValueInUsd);
    }

    /**
     * 计算token 的USD值(18位精度)
     */
    function _getUsdValue(
        address token,
        uint256 amount
    ) private view returns (uint256) {
        //token=weth amount=1
        AggregatorV3Interface priceFeed = AggregatorV3Interface(
            s_priceFeeds[token]
        );
        // price = 1000 $
        // 最后计算结果 = 1000 $
        //内置过时检查
        (, int256 price, , , ) = priceFeed.staleCheckLatestRoundData();
        // 1 ETH = 1000 USD
        // price feed=8 位小数  token amount 是 18 位小数 所以要统一精度： price * 1e10 → 对齐到 18 位

        // price = 1000 * 1e8，amount = 2 * 1e18
        // (price * 1e10) = 1000 * 1e18
        // × amount = 2000 * 1e36
        // ÷ 1e18 = 2000 * 1e18
        // 最后: 2000 USD（18 位精度）
        return
            ((uint256(price) * ADDITIONAL_FEED_PRECISION) * amount) / PRECISION;
    }

    function _calculateHealthFactor(
        uint256 totalDscMinted,
        uint256 collateralValueInUsd
    ) internal pure returns (uint256) {
        //其实正常就是collateralValueInUsd/totalDscMinted ，但是因为抵押的时候不可能按照1:1的价格给你，所以要*折扣得到抵押的价值
        //Health Factor 是一个“保守抵押率”，
        //通过对抵押物进行折扣，再和负载做比例
        //确保系统始终处于超额抵押状态
        if (totalDscMinted == 0) {
            //负债=0
            //你没有负债，风险是 0 → 绝对安全
            return type(uint256).max;
        }
        // 健康度 = （抵押物价值 × 折扣比例） ÷ 负债
        // collateralValueInUsd(抵押物的价值)= 100  LIQUIDATION_THRESHOLD(抵押折扣)=50 LIQUIDATION_PRECISION(精度)=100
        // collateralAdjustedForThreshold(折扣后的抵押物价值) = 50
        //LIQUIDATION_THRESHOLD) / LIQUIDATION_PRECISION 只是一个比列问题
        //collateralAdjustedForThreshold 是折扣
        uint256 collateralAdjustedForThreshold = (collateralValueInUsd *
            LIQUIDATION_THRESHOLD) / LIQUIDATION_PRECISION;
        //50 * 1e18 / 50 = 1 安全
        //如果抵押物跌到90， collateralAdjustedForThreshold= 90*0.5 = 45
        //Health Factor： 45 * 1e18 / 50 = 0.9e18 小于 1e18 → 可被清算
        return (collateralAdjustedForThreshold * PRECISION) / totalDscMinted;
    }

    /**
     * core: 风控
     */
    function _revertIfHealthFactorIsBroken(address user) internal view {
        uint256 userHealthFactor = _healthFactor(user);
        if (userHealthFactor < MIN_HEALTH_FACTOR) {
            //触发了安全标准
            revert DSCEngine__BreaksHealthFactor(userHealthFactor);
        }
    }

    ////////////////////////////////////////////////////////////////////////////
    ////////////////////////////////////////////////////////////////////////////
    // External & Public View & Pure Functions
    ////////////////////////////////////////////////////////////////////////////
    ////////////////////////////////////////////////////////////////////////////

    /**
     * 计算用户抵押总值
     */
    function getAccountCollateralValue(
        address user
    ) public view returns (uint256 totalCollateralValueInUsd) {
        for (uint256 index = 0; index < s_collateralTokens.length; index++) {
            address token = s_collateralTokens[index];
            //该用户在token上的抵押数量 比如抵押了一个weth amount=1
            uint256 amount = s_collateralDesposited[user][token];
            totalCollateralValueInUsd += _getUsdValue(token, amount);
        }
        //用户所有的抵押物的总价值
        return totalCollateralValueInUsd;
    }

    /**
     * 计算token数量 =  usdAmount / price
     */
    function getTokenAmountFromUsd(
        address token,
        uint256 usdAmountInWei
    ) public view returns (uint256) {
        //根据token的数量得到美元数量
        AggregatorV3Interface priceFeed = AggregatorV3Interface(
            s_priceFeeds[token]
        );
        (, int256 price, , , ) = priceFeed.latestRoundData();
        //tokenAmount = usdAmount / price
        //usdAmountInWei = USD × 1e18 、 price = 2000 * 1e8 = token的数量算出来就是18位了
        return ((usdAmountInWei * PRECISION) /
            (uint256(price) * ADDITIONAL_FEED_PRECISION));
    }

    /**
     * 计算token usd价值 =  价格 * token数量
     */
    function getUsdValue(
        address token,
        uint256 amount // in WEI
    ) external view returns (uint256) {
        return _getUsdValue(token, amount);
    }

    /**
     * 对外的获取账本的信息
     */
    function getAccountInfomation(
        address user
    )
        external
        view
        returns (uint256 totalDscMinted, uint256 collateralValueInUsd)
    {
        return _getAccountInformation(user);
    }

    function getCollateralTokens() external view returns (address[] memory) {
        return s_collateralTokens;
    }

    function getCollateralBalanceOfUser(
        address user,
        address token
    ) external view returns (uint256) {
        return s_collateralDesposited[user][token];
    }

    function getCollateralTokenPriceFeed(
        address token
    ) external view returns (address) {
        return s_priceFeeds[token];
    }
}
