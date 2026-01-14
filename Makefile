.PHONY: all test deploy

build :; forge build

test :; forge test

install :; forge install cyfrin/foundry-devops@0.2.2 && forge install smartcontractkit/chainlink-brownie-contracts@1.1.1 && forge install foundry-rs/forge-std@v1.8.2 && forge install transmissions11/solmate@v6 && forge install OpenZeppelin/openzeppelin-contracts


deploy-sepolia:
	@forge script script/DecentralizedStableCoin.s.sol:DecentralizedStableCoin --rpc-url $(SEPOLIA_RPC_URL) --account myaccount --broadcast --verify --etherscan-api-key $(ETHERSCAN_API_KEY) -vvvv


verify-contract:
	@forge verify-contract 0x5601466E4F411619b41C1C8655dcf469E6931339 src/Raffle.sol:Raffle --etherscan-api-key $(ETHERSCAN_API_KEY) --rpc-url $(SEPOLIA_RPC_URL) --show-standard-json-input > json.json