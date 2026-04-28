// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IRadiusStreamChannel {
    struct Channel {
        bool finalized;
        uint64 closeRequestedAt;
        address payer;
        address payee;
        address token;
        address authorizedSigner;
        uint128 deposit;
        uint128 settled;
    }

    event ChannelOpened(
        bytes32 indexed channelId,
        address indexed payer,
        address indexed payee,
        address token,
        address authorizedSigner,
        bytes32 salt,
        uint128 deposit
    );

    event TopUp(
        bytes32 indexed channelId,
        address indexed payer,
        address indexed payee,
        uint128 additionalDeposit,
        uint128 newDeposit
    );

    event Settled(
        bytes32 indexed channelId,
        address indexed payer,
        address indexed payee,
        uint128 cumulativeAmount,
        uint128 deltaPaid,
        uint128 newSettled
    );

    event CloseRequested(
        bytes32 indexed channelId,
        address indexed payer,
        address indexed payee,
        uint64 closeGraceEnd
    );

    event CloseRequestCancelled(
        bytes32 indexed channelId,
        address indexed payer,
        address indexed payee
    );

    event ChannelClosed(
        bytes32 indexed channelId,
        address indexed payer,
        address indexed payee,
        uint128 settledToPayee,
        uint128 refundedToPayer
    );

    error ChannelAlreadyExists();
    error ChannelNotFound();
    error ChannelFinalized();
    error ZeroDeposit();
    error ZeroAddress();
    error InvalidSignature();
    error CumulativeBelowSettled();
    error CumulativeExceedsDeposit();
    error NotPayer();
    error NotPayee();
    error CloseNotRequested();
    error GracePeriodNotElapsed();
    error CloseAlreadyRequested();

    function open(
        address payee,
        address token,
        uint128 deposit,
        bytes32 salt,
        address authorizedSigner
    ) external returns (bytes32 channelId);

    function topUp(bytes32 channelId, uint128 additionalDeposit) external;

    function settle(bytes32 channelId, uint128 cumulativeAmount, bytes memory signature) external;

    function close(bytes32 channelId, uint128 cumulativeAmount, bytes memory signature) external;

    function requestClose(bytes32 channelId) external;

    function cancelClose(bytes32 channelId) external;

    function withdraw(bytes32 channelId) external;

    function getChannel(bytes32 channelId) external view returns (Channel memory);

    function computeChannelId(
        address payer,
        address payee,
        address token,
        bytes32 salt,
        address authorizedSigner
    ) external view returns (bytes32);

    function getVoucherDigest(bytes32 channelId, uint128 cumulativeAmount)
        external
        view
        returns (bytes32);

    function CLOSE_GRACE_PERIOD() external view returns (uint64);

    function VOUCHER_TYPEHASH() external view returns (bytes32);
}
