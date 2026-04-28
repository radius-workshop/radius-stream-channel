// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {RadiusStreamChannel} from "../src/RadiusStreamChannel.sol";
import {IRadiusStreamChannel} from "../src/IRadiusStreamChannel.sol";
import {MockUSDC} from "../src/MockUSDC.sol";

contract RadiusStreamChannelTest is Test {
    RadiusStreamChannel public escrow;
    MockUSDC public usdc;

    address payer;
    uint256 payerKey;
    address payee;
    uint256 payeeKey;
    address signer;
    uint256 signerKey;

    bytes32 constant SALT = bytes32(uint256(1));
    uint128 constant DEPOSIT = 1000e6; // 1000 USDC

    function setUp() public {
        escrow = new RadiusStreamChannel();
        usdc = new MockUSDC();

        (payer, payerKey) = makeAddrAndKey("payer");
        (payee, payeeKey) = makeAddrAndKey("payee");
        (signer, signerKey) = makeAddrAndKey("signer");

        usdc.mint(payer, 10_000e6);

        vm.prank(payer);
        usdc.approve(address(escrow), type(uint256).max);
    }

    // --- Helpers ---

    function _openChannel() internal returns (bytes32) {
        vm.prank(payer);
        return escrow.open(payee, address(usdc), DEPOSIT, SALT, signer);
    }

    function _signVoucher(bytes32 channelId, uint128 cumulativeAmount)
        internal
        view
        returns (bytes memory)
    {
        bytes32 digest = escrow.getVoucherDigest(channelId, cumulativeAmount);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerKey, digest);
        return abi.encodePacked(r, s, v);
    }

    // --- open() ---

    function test_open_creates_channel() public {
        bytes32 channelId = _openChannel();

        IRadiusStreamChannel.Channel memory ch = escrow.getChannel(channelId);
        assertEq(ch.payer, payer);
        assertEq(ch.payee, payee);
        assertEq(ch.token, address(usdc));
        assertEq(ch.authorizedSigner, signer);
        assertEq(ch.deposit, DEPOSIT);
        assertEq(ch.settled, 0);
        assertFalse(ch.finalized);
    }

    function test_open_transfers_deposit() public {
        uint256 balanceBefore = usdc.balanceOf(payer);
        _openChannel();
        assertEq(usdc.balanceOf(payer), balanceBefore - DEPOSIT);
        assertEq(usdc.balanceOf(address(escrow)), DEPOSIT);
    }

    function test_open_defaults_signer_to_payer() public {
        vm.prank(payer);
        bytes32 channelId = escrow.open(payee, address(usdc), DEPOSIT, SALT, address(0));

        IRadiusStreamChannel.Channel memory ch = escrow.getChannel(channelId);
        assertEq(ch.authorizedSigner, payer);
    }

    function test_open_reverts_zero_payee() public {
        vm.prank(payer);
        vm.expectRevert(IRadiusStreamChannel.ZeroAddress.selector);
        escrow.open(address(0), address(usdc), DEPOSIT, SALT, signer);
    }

    function test_open_reverts_zero_token() public {
        vm.prank(payer);
        vm.expectRevert(IRadiusStreamChannel.ZeroAddress.selector);
        escrow.open(payee, address(0), DEPOSIT, SALT, signer);
    }

    function test_open_reverts_zero_deposit() public {
        vm.prank(payer);
        vm.expectRevert(IRadiusStreamChannel.ZeroDeposit.selector);
        escrow.open(payee, address(usdc), 0, SALT, signer);
    }

    function test_open_reverts_duplicate() public {
        _openChannel();
        vm.prank(payer);
        vm.expectRevert(IRadiusStreamChannel.ChannelAlreadyExists.selector);
        escrow.open(payee, address(usdc), DEPOSIT, SALT, signer);
    }

    // --- topUp() ---

    function test_topUp_increases_deposit() public {
        bytes32 channelId = _openChannel();
        uint128 extra = 500e6;

        vm.prank(payer);
        escrow.topUp(channelId, extra);

        IRadiusStreamChannel.Channel memory ch = escrow.getChannel(channelId);
        assertEq(ch.deposit, DEPOSIT + extra);
        assertEq(usdc.balanceOf(address(escrow)), DEPOSIT + extra);
    }

    function test_topUp_reverts_zero() public {
        bytes32 channelId = _openChannel();
        vm.expectRevert(IRadiusStreamChannel.ZeroDeposit.selector);
        escrow.topUp(channelId, 0);
    }

    function test_topUp_reverts_finalized() public {
        bytes32 channelId = _openChannel();
        bytes memory sig = _signVoucher(channelId, 0);

        vm.prank(payee);
        escrow.close(channelId, 0, sig);

        vm.expectRevert(IRadiusStreamChannel.ChannelFinalized.selector);
        escrow.topUp(channelId, 100e6);
    }

    // --- settle() ---

    function test_settle_partial() public {
        bytes32 channelId = _openChannel();
        uint128 amount = 200e6;
        bytes memory sig = _signVoucher(channelId, amount);

        escrow.settle(channelId, amount, sig);

        IRadiusStreamChannel.Channel memory ch = escrow.getChannel(channelId);
        assertEq(ch.settled, amount);
        assertEq(usdc.balanceOf(payee), amount);
        assertFalse(ch.finalized);
    }

    function test_settle_incremental() public {
        bytes32 channelId = _openChannel();

        bytes memory sig1 = _signVoucher(channelId, 100e6);
        escrow.settle(channelId, 100e6, sig1);

        bytes memory sig2 = _signVoucher(channelId, 300e6);
        escrow.settle(channelId, 300e6, sig2);

        IRadiusStreamChannel.Channel memory ch = escrow.getChannel(channelId);
        assertEq(ch.settled, 300e6);
        assertEq(usdc.balanceOf(payee), 300e6);
    }

    function test_settle_reverts_below_settled() public {
        bytes32 channelId = _openChannel();

        bytes memory sig1 = _signVoucher(channelId, 200e6);
        escrow.settle(channelId, 200e6, sig1);

        bytes memory sig2 = _signVoucher(channelId, 100e6);
        vm.expectRevert(IRadiusStreamChannel.CumulativeBelowSettled.selector);
        escrow.settle(channelId, 100e6, sig2);
    }

    function test_settle_reverts_exceeds_deposit() public {
        bytes32 channelId = _openChannel();
        uint128 tooMuch = DEPOSIT + 1;

        bytes memory sig = _signVoucher(channelId, tooMuch);
        vm.expectRevert(IRadiusStreamChannel.CumulativeExceedsDeposit.selector);
        escrow.settle(channelId, tooMuch, sig);
    }

    function test_settle_reverts_wrong_signer() public {
        bytes32 channelId = _openChannel();
        uint128 amount = 100e6;

        bytes32 digest = escrow.getVoucherDigest(channelId, amount);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(payeeKey, digest);
        bytes memory badSig = abi.encodePacked(r, s, v);

        vm.expectRevert(IRadiusStreamChannel.InvalidSignature.selector);
        escrow.settle(channelId, amount, badSig);
    }

    // --- close() ---

    function test_close_settles_and_refunds() public {
        bytes32 channelId = _openChannel();
        uint128 finalAmount = 700e6;
        bytes memory sig = _signVoucher(channelId, finalAmount);

        vm.prank(payee);
        escrow.close(channelId, finalAmount, sig);

        IRadiusStreamChannel.Channel memory ch = escrow.getChannel(channelId);
        assertTrue(ch.finalized);
        assertEq(usdc.balanceOf(payee), finalAmount);
        assertEq(usdc.balanceOf(payer), 10_000e6 - DEPOSIT + (DEPOSIT - finalAmount));
    }

    function test_close_after_partial_settle() public {
        bytes32 channelId = _openChannel();

        bytes memory sig1 = _signVoucher(channelId, 200e6);
        escrow.settle(channelId, 200e6, sig1);

        bytes memory sig2 = _signVoucher(channelId, 500e6);
        vm.prank(payee);
        escrow.close(channelId, 500e6, sig2);

        assertEq(usdc.balanceOf(payee), 500e6);
        assertEq(usdc.balanceOf(payer), 10_000e6 - DEPOSIT + 500e6);
    }

    function test_close_reverts_not_payee() public {
        bytes32 channelId = _openChannel();
        bytes memory sig = _signVoucher(channelId, 100e6);

        vm.prank(payer);
        vm.expectRevert(IRadiusStreamChannel.NotPayee.selector);
        escrow.close(channelId, 100e6, sig);
    }

    function test_close_zero_usage_full_refund() public {
        bytes32 channelId = _openChannel();
        bytes memory sig = _signVoucher(channelId, 0);

        vm.prank(payee);
        escrow.close(channelId, 0, sig);

        assertEq(usdc.balanceOf(payee), 0);
        assertEq(usdc.balanceOf(payer), 10_000e6);
    }

    // --- requestClose / cancelClose / withdraw ---

    function test_requestClose_sets_timestamp() public {
        bytes32 channelId = _openChannel();

        vm.prank(payer);
        escrow.requestClose(channelId);

        IRadiusStreamChannel.Channel memory ch = escrow.getChannel(channelId);
        assertEq(ch.closeRequestedAt, block.timestamp);
    }

    function test_requestClose_reverts_not_payer() public {
        bytes32 channelId = _openChannel();

        vm.prank(payee);
        vm.expectRevert(IRadiusStreamChannel.NotPayer.selector);
        escrow.requestClose(channelId);
    }

    function test_requestClose_reverts_already_requested() public {
        bytes32 channelId = _openChannel();

        vm.prank(payer);
        escrow.requestClose(channelId);

        vm.prank(payer);
        vm.expectRevert(IRadiusStreamChannel.CloseAlreadyRequested.selector);
        escrow.requestClose(channelId);
    }

    function test_cancelClose() public {
        bytes32 channelId = _openChannel();

        vm.prank(payer);
        escrow.requestClose(channelId);

        vm.prank(payer);
        escrow.cancelClose(channelId);

        IRadiusStreamChannel.Channel memory ch = escrow.getChannel(channelId);
        assertEq(ch.closeRequestedAt, 0);
    }

    function test_cancelClose_reverts_not_requested() public {
        bytes32 channelId = _openChannel();

        vm.prank(payer);
        vm.expectRevert(IRadiusStreamChannel.CloseNotRequested.selector);
        escrow.cancelClose(channelId);
    }

    function test_withdraw_after_grace() public {
        bytes32 channelId = _openChannel();

        bytes memory sig = _signVoucher(channelId, 300e6);
        escrow.settle(channelId, 300e6, sig);

        vm.prank(payer);
        escrow.requestClose(channelId);

        vm.warp(block.timestamp + escrow.CLOSE_GRACE_PERIOD() + 1);

        vm.prank(payer);
        escrow.withdraw(channelId);

        IRadiusStreamChannel.Channel memory ch = escrow.getChannel(channelId);
        assertTrue(ch.finalized);
        assertEq(usdc.balanceOf(payer), 10_000e6 - 300e6);
    }

    function test_withdraw_reverts_before_grace() public {
        bytes32 channelId = _openChannel();

        vm.prank(payer);
        escrow.requestClose(channelId);

        vm.warp(block.timestamp + escrow.CLOSE_GRACE_PERIOD() - 1);

        vm.prank(payer);
        vm.expectRevert(IRadiusStreamChannel.GracePeriodNotElapsed.selector);
        escrow.withdraw(channelId);
    }

    function test_withdraw_reverts_no_request() public {
        bytes32 channelId = _openChannel();

        vm.prank(payer);
        vm.expectRevert(IRadiusStreamChannel.CloseNotRequested.selector);
        escrow.withdraw(channelId);
    }

    // --- computeChannelId / getVoucherDigest ---

    function test_computeChannelId_deterministic() public view {
        bytes32 id1 = escrow.computeChannelId(payer, payee, address(usdc), SALT, signer);
        bytes32 id2 = escrow.computeChannelId(payer, payee, address(usdc), SALT, signer);
        assertEq(id1, id2);
    }

    function test_computeChannelId_differs_by_salt() public view {
        bytes32 id1 = escrow.computeChannelId(payer, payee, address(usdc), SALT, signer);
        bytes32 id2 =
            escrow.computeChannelId(payer, payee, address(usdc), bytes32(uint256(2)), signer);
        assertNotEq(id1, id2);
    }

    function test_getChannelsBatch() public {
        bytes32 channelId = _openChannel();
        bytes32[] memory ids = new bytes32[](2);
        ids[0] = channelId;
        ids[1] = bytes32(uint256(999));

        IRadiusStreamChannel.Channel[] memory channels = escrow.getChannelsBatch(ids);
        assertEq(channels.length, 2);
        assertEq(channels[0].payer, payer);
        assertEq(channels[1].payer, address(0));
    }

    // --- Edge cases ---

    function test_settle_same_amount_is_noop() public {
        bytes32 channelId = _openChannel();
        uint128 amount = 100e6;

        bytes memory sig1 = _signVoucher(channelId, amount);
        escrow.settle(channelId, amount, sig1);

        bytes memory sig2 = _signVoucher(channelId, amount);
        escrow.settle(channelId, amount, sig2);

        assertEq(usdc.balanceOf(payee), amount);
    }

    function test_close_full_deposit() public {
        bytes32 channelId = _openChannel();
        bytes memory sig = _signVoucher(channelId, DEPOSIT);

        vm.prank(payee);
        escrow.close(channelId, DEPOSIT, sig);

        assertEq(usdc.balanceOf(payee), DEPOSIT);
        assertEq(usdc.balanceOf(payer), 10_000e6 - DEPOSIT);
    }

    function test_anyone_can_topup() public {
        bytes32 channelId = _openChannel();
        address donor = makeAddr("donor");
        usdc.mint(donor, 500e6);

        vm.prank(donor);
        usdc.approve(address(escrow), 500e6);

        vm.prank(donor);
        escrow.topUp(channelId, 500e6);

        IRadiusStreamChannel.Channel memory ch = escrow.getChannel(channelId);
        assertEq(ch.deposit, DEPOSIT + 500e6);
    }

    function test_payee_can_settle_during_close_grace() public {
        bytes32 channelId = _openChannel();

        vm.prank(payer);
        escrow.requestClose(channelId);

        uint128 amount = 800e6;
        bytes memory sig = _signVoucher(channelId, amount);

        vm.prank(payee);
        escrow.close(channelId, amount, sig);

        assertEq(usdc.balanceOf(payee), amount);
        assertTrue(escrow.getChannel(channelId).finalized);
    }
}
