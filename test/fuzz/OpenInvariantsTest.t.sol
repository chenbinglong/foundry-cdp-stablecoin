 // // SPDX-License-Identifier: MIT

// //不变量测试 首先要做的就是 我们的不变量是什么?
// // 系统已经保持哪些属性
// // DSC的总供应量(债务) 应该小于 抵押物的总价值
// //第一个不变量测试 就是抛出大量的随机数据进行测试函数调用
// // get 试图函数 永远不应该revert

// // invariant测试 -> 无论怎么走，都不会出现“不合法的系统状态”。
// // 比如: DSC的总供应量(债务) 应该小于 抵押物的总价值 这个不管用户怎么抵押和销毁、赎回、最后一定满足DSC的总供应量(债务) 应该小于 抵押物的总价值
// // 如果出现了不符合 就说明系统设计出现了问题
// // 一旦invariant被打破，就说明是协议设计在某个路径下是错误的
// // Invariant 测试验证的是“协议的安全边界”，

// pragma solidity ^0.8.19;

// import {Test, console} from "forge-std/Test.sol";
// import {StdInvariant} from "forge-std/StdInvariant.sol";
// import {DeployDSC} from "script/DeployDSC.s.sol";
// import {DecentralizedStableCoin} from "src/DecentralizedStableCoin.sol";
// import {DSCEngine} from "src/DSCEngine.sol";
// import {HelperConfig} from "script/HelperConfig.s.sol";
// import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

// contract OpenInvariantsTest is StdInvariant, Test {
//     DeployDSC deployer;
//     DSCEngine public dsce;
//     DecentralizedStableCoin public dsc;
//     HelperConfig public helperConfig;

//     address public ethUsdPriceFeed;
//     address public btcUsdPriceFeed;
//     address public weth;
//     address public wbtc;
//     uint256 public deployerKey;

//     function setUp() external {
//         deployer = new DeployDSC();
//         (dsc, dsce, helperConfig) = deployer.run();

//         (
//             ethUsdPriceFeed,
//             btcUsdPriceFeed,
//             weth,
//             wbtc,
//             deployerKey
//         ) = helperConfig.activeNetworkConfig();

//         targetContract(address(dsce));
//     }

//     function invariant_protocolMustHaveMoreValueThanTotalSupply() public {
//         //DSC 总的供应量
//         uint256 totalSupply = dsc.totalSupply();
//         //抵押物充值的金额
//         uint256 totalWethDeposited = IERC20(weth).balanceOf(address(dsce));
//         uint256 totalWbtcDeposited = IERC20(wbtc).balanceOf(address(dsce));

//         //抵押物的价USD值
//         uint256 wethValue = dsce.getUsdValue(weth, totalWethDeposited);
//         uint256 wbtcValue = dsce.getUsdValue(wbtc, totalWethDeposited);

//         console.log("wethValue:", wethValue);
//         console.log("wbtcValue:", wbtcValue);
//         console.log("totalSupply:", totalSupply);

//         assert(wethValue + wethValue >= totalSupply);

//         //[PASS] invariant_protocolMustHaveMoreValueThanTotalSupply() (runs: 128, calls: 16384, reverts: 16384)
//         // 这个现象就是测试了16384次 回退了16384次 等于什么都没有做
//     }
// }
