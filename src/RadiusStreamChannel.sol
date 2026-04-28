// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {IRadiusStreamChannel} from "./IRadiusStreamChannel.sol";

contract RadiusStreamChannel is IRadiusStreamChannel, EIP712 {
    using SafeERC20 for IERC20;

    uint64 public constant CLOSE_GRACE_PERIOD = 1 days;

    bytes32 public constant VOUCHER_TYPEHASH =
        keccak256("Voucher(bytes32 channelId,uint128 cumulativeAmount)");

    mapping(bytes32 => Channel) internal _channels;

    constructor() EIP712("Radius Stream Channel", "1") {}

    function open(
        address payee,
        address token,
        uint128 deposit,
        bytes32 salt,
        address authorizedSigner
    ) external returns (bytes32 channelId) {
        if (payee == address(0) || token == address(0)) revert ZeroAddress();
        if (deposit == 0) revert ZeroDeposit();
        if (authorizedSigner == address(0)) {
            authorizedSigner = msg.sender;
        }

        channelId = _computeChannelId(msg.sender, payee, token, salt, authorizedSigner);
        if (_channels[channelId].payer != address(0)) revert ChannelAlreadyExists();

        _channels[channelId] = Channel({
            finalized: false,
            closeRequestedAt: 0,
            payer: msg.sender,
            payee: payee,
            token: token,
            authorizedSigner: authorizedSigner,
            deposit: deposit,
            settled: 0
        });

        IERC20(token).safeTransferFrom(msg.sender, address(this), deposit);

        emit ChannelOpened(channelId, msg.sender, payee, token, authorizedSigner, salt, deposit);
    }

    function topUp(bytes32 channelId, uint128 additionalDeposit) external {
        Channel storage ch = _requireActive(channelId);
        if (additionalDeposit == 0) revert ZeroDeposit();

        ch.deposit += additionalDeposit;
        IERC20(ch.token).safeTransferFrom(msg.sender, address(this), additionalDeposit);

        emit TopUp(channelId, ch.payer, ch.payee, additionalDeposit, ch.deposit);
    }

    function settle(bytes32 channelId, uint128 cumulativeAmount, bytes memory signature) external {
        Channel storage ch = _requireActive(channelId);
        _verifyCumulative(channelId, ch, cumulativeAmount, signature);

        uint128 delta = cumulativeAmount - ch.settled;
        ch.settled = cumulativeAmount;

        IERC20(ch.token).safeTransfer(ch.payee, delta);

        emit Settled(channelId, ch.payer, ch.payee, cumulativeAmount, delta, ch.settled);
    }

    function close(bytes32 channelId, uint128 cumulativeAmount, bytes memory signature) external {
        Channel storage ch = _requireActive(channelId);
        if (msg.sender != ch.payee) revert NotPayee();
        _verifyCumulative(channelId, ch, cumulativeAmount, signature);

        uint128 delta = cumulativeAmount - ch.settled;
        uint128 refund = ch.deposit - cumulativeAmount;

        ch.settled = cumulativeAmount;
        ch.finalized = true;

        IERC20 token = IERC20(ch.token);
        if (delta > 0) token.safeTransfer(ch.payee, delta);
        if (refund > 0) token.safeTransfer(ch.payer, refund);

        emit ChannelClosed(channelId, ch.payer, ch.payee, cumulativeAmount, refund);
    }

    function requestClose(bytes32 channelId) external {
        Channel storage ch = _requireActive(channelId);
        if (msg.sender != ch.payer) revert NotPayer();
        if (ch.closeRequestedAt != 0) revert CloseAlreadyRequested();

        ch.closeRequestedAt = uint64(block.timestamp);

        emit CloseRequested(
            channelId, ch.payer, ch.payee, uint64(block.timestamp) + CLOSE_GRACE_PERIOD
        );
    }

    function cancelClose(bytes32 channelId) external {
        Channel storage ch = _requireActive(channelId);
        if (msg.sender != ch.payer) revert NotPayer();
        if (ch.closeRequestedAt == 0) revert CloseNotRequested();

        ch.closeRequestedAt = 0;

        emit CloseRequestCancelled(channelId, ch.payer, ch.payee);
    }

    function withdraw(bytes32 channelId) external {
        Channel storage ch = _requireActive(channelId);
        if (msg.sender != ch.payer) revert NotPayer();
        if (ch.closeRequestedAt == 0) revert CloseNotRequested();
        if (block.timestamp < ch.closeRequestedAt + CLOSE_GRACE_PERIOD) {
            revert GracePeriodNotElapsed();
        }

        uint128 refund = ch.deposit - ch.settled;
        ch.finalized = true;

        if (refund > 0) {
            IERC20(ch.token).safeTransfer(ch.payer, refund);
        }

        emit ChannelClosed(channelId, ch.payer, ch.payee, ch.settled, refund);
    }

    // --- Views ---

    function getChannel(bytes32 channelId) external view returns (Channel memory) {
        return _channels[channelId];
    }

    function getChannelsBatch(bytes32[] calldata channelIds)
        external
        view
        returns (Channel[] memory)
    {
        Channel[] memory result = new Channel[](channelIds.length);
        for (uint256 i = 0; i < channelIds.length; i++) {
            result[i] = _channels[channelIds[i]];
        }
        return result;
    }

    function computeChannelId(
        address payer,
        address payee,
        address token,
        bytes32 salt,
        address authorizedSigner
    ) external view returns (bytes32) {
        return _computeChannelId(payer, payee, token, salt, authorizedSigner);
    }

    function getVoucherDigest(bytes32 channelId, uint128 cumulativeAmount)
        external
        view
        returns (bytes32)
    {
        return _hashTypedDataV4(
            keccak256(abi.encode(VOUCHER_TYPEHASH, channelId, cumulativeAmount))
        );
    }

    // --- Internals ---

    function _computeChannelId(
        address payer,
        address payee,
        address token,
        bytes32 salt,
        address authorizedSigner
    ) internal view returns (bytes32) {
        return keccak256(
            abi.encode(payer, payee, token, salt, authorizedSigner, address(this), block.chainid)
        );
    }

    function _requireActive(bytes32 channelId) internal view returns (Channel storage ch) {
        ch = _channels[channelId];
        if (ch.payer == address(0)) revert ChannelNotFound();
        if (ch.finalized) revert ChannelFinalized();
    }

    function _verifyCumulative(
        bytes32 channelId,
        Channel storage ch,
        uint128 cumulativeAmount,
        bytes memory signature
    ) internal view {
        if (cumulativeAmount < ch.settled) revert CumulativeBelowSettled();
        if (cumulativeAmount > ch.deposit) revert CumulativeExceedsDeposit();

        bytes32 digest = _hashTypedDataV4(
            keccak256(abi.encode(VOUCHER_TYPEHASH, channelId, cumulativeAmount))
        );

        address signer = ECDSA.recover(digest, signature);
        if (signer != ch.authorizedSigner) revert InvalidSignature();
    }
}
