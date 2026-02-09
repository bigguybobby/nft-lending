// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title NFTLending — Borrow ETH against NFT collateral
interface IERC721 {
    function transferFrom(address from, address to, uint256 tokenId) external;
    function ownerOf(uint256 tokenId) external view returns (address);
}

contract NFTLending {
    struct Loan {
        address borrower;
        address nft;
        uint256 tokenId;
        uint256 principal;
        uint256 interest;    // basis points (e.g. 500 = 5%)
        uint256 startTime;
        uint256 duration;
        bool repaid;
        bool liquidated;
    }

    address public owner;
    uint256 public loanCount;
    uint256 public maxLTV;           // basis points (e.g. 5000 = 50%)
    uint256 public liquidationBonus; // basis points (e.g. 500 = 5%)
    mapping(uint256 => Loan) public loans;
    mapping(address => uint256) public floorPrices; // owner-set floor prices per collection

    event LoanCreated(uint256 indexed id, address indexed borrower, address nft, uint256 tokenId, uint256 principal);
    event LoanRepaid(uint256 indexed id);
    event LoanLiquidated(uint256 indexed id, address indexed liquidator);
    event FloorPriceSet(address indexed nft, uint256 price);

    modifier onlyOwner() { require(msg.sender == owner, "not owner"); _; }

    constructor(uint256 _maxLTV, uint256 _interestBps, uint256 _liquidationBonus) {
        require(_maxLTV > 0 && _maxLTV <= 8000, "invalid LTV");
        require(_interestBps <= 5000, "interest too high");
        owner = msg.sender;
        maxLTV = _maxLTV;
        liquidationBonus = _liquidationBonus;
    }

    receive() external payable {}

    function setFloorPrice(address _nft, uint256 _price) external onlyOwner {
        require(_nft != address(0), "zero nft");
        require(_price > 0, "zero price");
        floorPrices[_nft] = _price;
        emit FloorPriceSet(_nft, _price);
    }

    function borrow(address _nft, uint256 _tokenId, uint256 _amount, uint256 _duration, uint256 _interestBps) external {
        require(_nft != address(0), "zero nft");
        require(_amount > 0, "zero amount");
        require(_duration >= 1 hours && _duration <= 365 days, "invalid duration");
        require(_interestBps <= 5000, "interest too high");

        uint256 floor = floorPrices[_nft];
        require(floor > 0, "no floor price");
        uint256 maxBorrow = (floor * maxLTV) / 10000;
        require(_amount <= maxBorrow, "exceeds LTV");
        require(address(this).balance >= _amount, "insufficient liquidity");

        IERC721(_nft).transferFrom(msg.sender, address(this), _tokenId);

        uint256 id = loanCount++;
        loans[id] = Loan(msg.sender, _nft, _tokenId, _amount, _interestBps, block.timestamp, _duration, false, false);

        (bool ok,) = msg.sender.call{value: _amount}("");
        require(ok, "transfer failed");
        emit LoanCreated(id, msg.sender, _nft, _tokenId, _amount);
    }

    function repay(uint256 _loanId) external payable {
        Loan storage l = loans[_loanId];
        require(l.borrower != address(0), "no loan");
        require(!l.repaid && !l.liquidated, "loan closed");
        require(msg.sender == l.borrower, "not borrower");

        uint256 owed = _amountOwed(_loanId);
        require(msg.value >= owed, "insufficient repayment");

        l.repaid = true;
        IERC721(l.nft).transferFrom(address(this), l.borrower, l.tokenId);

        if (msg.value > owed) {
            (bool ok,) = msg.sender.call{value: msg.value - owed}("");
            require(ok, "refund failed");
        }
        emit LoanRepaid(_loanId);
    }

    function liquidate(uint256 _loanId) external {
        Loan storage l = loans[_loanId];
        require(l.borrower != address(0), "no loan");
        require(!l.repaid && !l.liquidated, "loan closed");
        require(block.timestamp > l.startTime + l.duration, "not expired");

        l.liquidated = true;
        IERC721(l.nft).transferFrom(address(this), msg.sender, l.tokenId);
        emit LoanLiquidated(_loanId, msg.sender);
    }

    function amountOwed(uint256 _loanId) external view returns (uint256) {
        return _amountOwed(_loanId);
    }

    function _amountOwed(uint256 _loanId) internal view returns (uint256) {
        Loan storage l = loans[_loanId];
        return l.principal + (l.principal * l.interest / 10000);
    }

    function withdraw(uint256 _amount) external onlyOwner {
        require(_amount <= address(this).balance, "insufficient");
        (bool ok,) = owner.call{value: _amount}("");
        require(ok, "transfer failed");
    }
}
