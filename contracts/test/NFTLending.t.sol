// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/NFTLending.sol";

contract MockNFT {
    mapping(uint256 => address) public ownerOf;
    function mint(address to, uint256 id) external { ownerOf[id] = to; }
    function transferFrom(address from, address to, uint256 id) external {
        require(ownerOf[id] == from, "not owner");
        ownerOf[id] = to;
    }
}

contract NFTLendingTest is Test {
    NFTLending lending;
    MockNFT nft;
    address alice;
    address bob = makeAddr("bob");

    function setUp() public {
        vm.warp(10000);
        alice = address(this);
        lending = new NFTLending(5000, 500, 500); // 50% LTV, 5% interest, 5% liq bonus
        vm.deal(address(lending), 100 ether);
        nft = new MockNFT();
        nft.mint(alice, 1);
        nft.mint(bob, 2);
        lending.setFloorPrice(address(nft), 10 ether);
    }

    function _borrow() internal {
        nft.transferFrom(alice, alice, 1); // confirm ownership
        lending.borrow(address(nft), 1, 4 ether, 30 days, 500);
    }

    // ─── Constructor ─────────────────────────────────────────────────
    function test_constructor() public view { assertEq(lending.maxLTV(), 5000); }
    function test_constructor_invalidLTV() public { vm.expectRevert("invalid LTV"); new NFTLending(0, 500, 500); }
    function test_constructor_highLTV() public { vm.expectRevert("invalid LTV"); new NFTLending(9000, 500, 500); }

    // ─── Floor Price ─────────────────────────────────────────────────
    function test_setFloor() public view { assertEq(lending.floorPrices(address(nft)), 10 ether); }
    function test_setFloor_zeroNft() public { vm.expectRevert("zero nft"); lending.setFloorPrice(address(0), 1); }
    function test_setFloor_zeroPrice() public { vm.expectRevert("zero price"); lending.setFloorPrice(address(nft), 0); }

    // ─── Borrow ──────────────────────────────────────────────────────
    function test_borrow() public {
        uint256 bal = alice.balance;
        _borrow();
        assertEq(alice.balance, bal + 4 ether);
        assertEq(lending.loanCount(), 1);
    }

    function test_borrow_exceedsLTV() public {
        vm.expectRevert("exceeds LTV");
        lending.borrow(address(nft), 1, 6 ether, 30 days, 500); // 60% > 50%
    }

    function test_borrow_noFloor() public {
        MockNFT nft2 = new MockNFT(); nft2.mint(alice, 1);
        vm.expectRevert("no floor price");
        lending.borrow(address(nft2), 1, 1 ether, 30 days, 500);
    }

    function test_borrow_zeroAmount() public { vm.expectRevert("zero amount"); lending.borrow(address(nft), 1, 0, 30 days, 500); }
    function test_borrow_invalidDuration() public { vm.expectRevert("invalid duration"); lending.borrow(address(nft), 1, 1 ether, 30 minutes, 500); }
    function test_borrow_highInterest() public { vm.expectRevert("interest too high"); lending.borrow(address(nft), 1, 1 ether, 30 days, 6000); }

    // ─── Repay ───────────────────────────────────────────────────────
    function test_repay() public {
        _borrow();
        uint256 owed = lending.amountOwed(0);
        assertEq(owed, 4.2 ether); // 4 + 5%
        lending.repay{value: 4.2 ether}(0);
        assertEq(nft.ownerOf(1), alice);
    }

    function test_repay_overpay() public {
        _borrow();
        uint256 bal = alice.balance;
        lending.repay{value: 5 ether}(0);
        assertEq(alice.balance, bal - 4.2 ether); // refunded excess
    }

    function test_repay_insufficient() public {
        _borrow();
        vm.expectRevert("insufficient repayment");
        lending.repay{value: 1 ether}(0);
    }

    function test_repay_notBorrower() public {
        _borrow();
        vm.deal(bob, 5 ether);
        vm.prank(bob); vm.expectRevert("not borrower"); lending.repay{value: 5 ether}(0);
    }

    function test_repay_closed() public {
        _borrow();
        lending.repay{value: 4.2 ether}(0);
        vm.expectRevert("loan closed"); lending.repay{value: 4.2 ether}(0);
    }

    // ─── Liquidate ───────────────────────────────────────────────────
    function test_liquidate() public {
        _borrow();
        vm.warp(block.timestamp + 31 days);
        vm.prank(bob);
        lending.liquidate(0);
        assertEq(nft.ownerOf(1), bob);
    }

    function test_liquidate_notExpired() public {
        _borrow();
        vm.prank(bob); vm.expectRevert("not expired"); lending.liquidate(0);
    }

    function test_liquidate_closed() public {
        _borrow();
        lending.repay{value: 4.2 ether}(0);
        vm.warp(block.timestamp + 31 days);
        vm.prank(bob); vm.expectRevert("loan closed"); lending.liquidate(0);
    }

    // ─── Admin ───────────────────────────────────────────────────────
    function test_withdraw() public {
        uint256 bal = alice.balance;
        lending.withdraw(1 ether);
        assertEq(alice.balance, bal + 1 ether);
    }
    function test_withdraw_insufficient() public { vm.expectRevert("insufficient"); lending.withdraw(999 ether); }

    receive() external payable {}
}
