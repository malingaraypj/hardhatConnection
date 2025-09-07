// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Charity Donation Campaigns
/// @author ...
/// @notice Create donation campaigns, receive funds, withdraw, and refund when applicable.
/// @dev No external deps; includes lightweight Ownable and ReentrancyGuard.

contract DonationCampaigns {
    /*//////////////////////////////////////////////////////////////
                               TYPES
    //////////////////////////////////////////////////////////////*/

    enum FundingType {
        AllOrNothing, // creator can withdraw only if goal met after deadline
        Flexible      // creator can withdraw anytime; donors can't refund unless canceled
    }

    struct Campaign {
        uint256 id;
        address payable creator;
        string title;
        string descriptionURI; // e.g., IPFS/HTTPS metadata with details, images, proofs
        uint256 goal;          // in wei
        uint64  deadline;      // unix timestamp (seconds)
        FundingType fundingType;
        uint256 totalRaised;    // total donated to this campaign
        uint256 amountWithdrawn;// amount already withdrawn by creator
        bool    canceled;       // if true, donations refundable; creator cannot withdraw
    }

    struct Donation {
        address donor;
        uint256 amount;
        uint64  timestamp;
    }

    /*//////////////////////////////////////////////////////////////
                               STORAGE
    //////////////////////////////////////////////////////////////*/

    // Ownership
    address public owner;

    // Pausable
    bool public paused;

    // Campaigns
    uint256 public nextCampaignId;
    mapping(uint256 => Campaign) private campaigns;
    uint256[] private campaignIds; // for enumeration

    // Donations per campaign
    mapping(uint256 => Donation[]) private donationsByCampaign;
    // Total contributed by a donor to a campaign (used for refunds)
    mapping(uint256 => mapping(address => uint256)) private contributionOf;

    /*//////////////////////////////////////////////////////////////
                               EVENTS
    //////////////////////////////////////////////////////////////*/

    event CampaignCreated(
        uint256 indexed id,
        address indexed creator,
        string title,
        string descriptionURI,
        uint256 goal,
        uint64 deadline,
        FundingType fundingType
    );

    event DonationReceived(
        uint256 indexed id,
        address indexed donor,
        uint256 amount
    );

    event Withdrawn(
        uint256 indexed id,
        address indexed creator,
        uint256 amount
    );

    event Refunded(
        uint256 indexed id,
        address indexed donor,
        uint256 amount
    );

    event CampaignCanceled(uint256 indexed id);
    event Paused(address indexed by);
    event Unpaused(address indexed by);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    /*//////////////////////////////////////////////////////////////
                        OWNABLE & REENTRANCY GUARD
    //////////////////////////////////////////////////////////////*/

    error NotOwner();
    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    // Simple nonReentrant guard
    uint256 private unlocked = 1;
    modifier nonReentrant() {
        require(unlocked == 1, "REENTRANCY");
        unlocked = 0;
        _;
        unlocked = 1;
    }

    modifier whenNotPaused() {
        require(!paused, "PAUSED");
        _;
    }

    constructor() {
        owner = msg.sender;
        emit OwnershipTransferred(address(0), msg.sender);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "ZERO_ADDR");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }

    function pause() external onlyOwner {
        require(!paused, "ALREADY_PAUSED");
        paused = true;
        emit Paused(msg.sender);
    }

    function unpause() external onlyOwner {
        require(paused, "NOT_PAUSED");
        paused = false;
        emit Unpaused(msg.sender);
    }

    /*//////////////////////////////////////////////////////////////
                         CAMPAIGN LIFECYCLE
    //////////////////////////////////////////////////////////////*/

    /// @notice Create a new donation campaign
    /// @param title Short title
    /// @param descriptionURI Off-chain metadata URI (IPFS/HTTPS)
    /// @param goal Target amount in wei (>0) for AllOrNothing; for Flexible it can be 0 if desired
    /// @param deadline Unix timestamp in the future (>= now + 1 hour is recommended)
    /// @param fundingType AllOrNothing or Flexible
    /// @return campaignId The new campaign ID
    function createCampaign(
        string calldata title,
        string calldata descriptionURI,
        uint256 goal,
        uint64  deadline,
        FundingType fundingType
    ) external whenNotPaused returns (uint256 campaignId) {
        require(bytes(title).length != 0, "TITLE_REQUIRED");
        require(deadline > block.timestamp, "DEADLINE_IN_PAST");

        if (fundingType == FundingType.AllOrNothing) {
            require(goal > 0, "GOAL_REQUIRED");
        }

        campaignId = nextCampaignId++;
        Campaign storage c = campaigns[campaignId];
        c.id = campaignId;
        c.creator = payable(msg.sender);
        c.title = title;
        c.descriptionURI = descriptionURI;
        c.goal = goal;
        c.deadline = deadline;
        c.fundingType = fundingType;
        // other fields default to zero/false

        campaignIds.push(campaignId);

        emit CampaignCreated(
            campaignId,
            msg.sender,
            title,
            descriptionURI,
            goal,
            deadline,
            fundingType
        );
    }

    /// @notice Cancel a campaign (by creator). Enables refunds; creator can no longer withdraw.
    /// @dev Can be called anytime by creator; cannot be undone.
    function cancelCampaign(uint256 campaignId) external {
        Campaign storage c = campaigns[campaignId];
        require(c.creator != address(0), "NO_CAMPAIGN");
        require(msg.sender == c.creator, "NOT_CREATOR");
        require(!c.canceled, "ALREADY_CANCELED");

        c.canceled = true;
        emit CampaignCanceled(campaignId);
    }

    /*//////////////////////////////////////////////////////////////
                              DONATIONS
    //////////////////////////////////////////////////////////////*/

    /// @notice Donate ETH to a specific campaign
    function donate(uint256 campaignId) external payable whenNotPaused nonReentrant {
        Campaign storage c = campaigns[campaignId];
        require(c.creator != address(0), "NO_CAMPAIGN");
        require(!c.canceled, "CANCELED");
        require(msg.value > 0, "ZERO_VALUE");

        // For AllOrNothing, disallow donations after deadline
        if (c.fundingType == FundingType.AllOrNothing) {
            require(block.timestamp <= c.deadline, "DEADLINE_PASSED");
        }

        c.totalRaised += msg.value;
        contributionOf[campaignId][msg.sender] += msg.value;

        donationsByCampaign[campaignId].push(
            Donation({
                donor: msg.sender,
                amount: msg.value,
                timestamp: uint64(block.timestamp)
            })
        );

        emit DonationReceived(campaignId, msg.sender, msg.value);
    }

    /// @dev Disallow plain ETH transfers to avoid untracked funds.
    receive() external payable {
        revert("USE_DONATE");
    }
    fallback() external payable {
        revert("USE_DONATE");
    }

    /*//////////////////////////////////////////////////////////////
                              WITHDRAWALS
    //////////////////////////////////////////////////////////////*/

    /// @notice Withdraw available funds for a campaign (creator only).
    /// @dev For Flexible: can withdraw anytime (not canceled).
    ///      For AllOrNothing: only after deadline AND goal met.
    function withdraw(uint256 campaignId) external nonReentrant {
        Campaign storage c = campaigns[campaignId];
        require(c.creator != address(0), "NO_CAMPAIGN");
        require(msg.sender == c.creator, "NOT_CREATOR");
        require(!c.canceled, "CANCELED");

        if (c.fundingType == FundingType.AllOrNothing) {
            require(block.timestamp > c.deadline, "BEFORE_DEADLINE");
            require(c.totalRaised >= c.goal, "GOAL_NOT_MET");
        }
        // Flexible: withdraw anytime

        uint256 available = c.totalRaised - c.amountWithdrawn;
        require(available > 0, "NOTHING_TO_WITHDRAW");

        c.amountWithdrawn += available;

        // Checks-Effects-Interactions pattern already followed; now transfer
        (bool ok, ) = c.creator.call{value: available}("");
        require(ok, "TRANSFER_FAILED");

        emit Withdrawn(campaignId, c.creator, available);
    }

    /*//////////////////////////////////////////////////////////////
                                REFUNDS
    //////////////////////////////////////////////////////////////*/

    /// @notice Claim a refund for a donation to a campaign.
    /// @dev Allowed if campaign is canceled, or (AllOrNothing AND after deadline AND goal not met).
    function refund(uint256 campaignId) external nonReentrant {
        Campaign storage c = campaigns[campaignId];
        require(c.creator != address(0), "NO_CAMPAIGN");

        bool refundable = c.canceled ||
            (
                c.fundingType == FundingType.AllOrNothing &&
                block.timestamp > c.deadline &&
                c.totalRaised < c.goal
            );

        require(refundable, "REFUND_NOT_AVAILABLE");

        uint256 contributed = contributionOf[campaignId][msg.sender];
        require(contributed > 0, "NOTHING_TO_REFUND");

        // Effect before interaction
        contributionOf[campaignId][msg.sender] = 0;

        (bool ok, ) = payable(msg.sender).call{value: contributed}("");
        require(ok, "REFUND_TRANSFER_FAILED");

        emit Refunded(campaignId, msg.sender, contributed);
    }

    /*//////////////////////////////////////////////////////////////
                          READ / HELPER FUNCTIONS
    //////////////////////////////////////////////////////////////*/

    function getCampaign(uint256 campaignId) external view returns (Campaign memory) {
        Campaign memory c = campaigns[campaignId];
        require(c.creator != address(0), "NO_CAMPAIGN");
        return c;
    }

    function getCampaignCount() external view returns (uint256) {
        return campaignIds.length;
    }

    /// @notice Enumerate campaigns with pagination
    /// @param offset starting index in the global campaignIds array
    /// @param limit max number of campaigns to return
// function getCampaigns(uint256 offset, uint256 limit) 
//     external 
//     view 
//     returns (Campaign[] memory out) 
// {
//     uint256 total = campaignIds.length;
//     if (offset >= total) {
//         return new Campaign;
//     }

//     uint256 end = offset + limit;
//     if (end > total) end = total;
//     uint256 size = end - offset;

//     out = new Campaign[](size);
//     for (uint256 i = 0; i < size; i++) {
//         out[i] = campaigns[campaignIds[offset + i]];
//     }
// }



    /// @notice Get donors and amounts for a campaign (for UI/analytics)
    function getDonations(uint256 campaignId)
        external
        view
        returns (address[] memory donors, uint256[] memory amounts, uint64[] memory timestamps)
    {
        Donation[] storage list = donationsByCampaign[campaignId];
        uint256 n = list.length;
        donors = new address[](n);
        amounts = new uint256[](n);
        timestamps = new uint64[](n);
        for (uint256 i = 0; i < n; i++) {
            donors[i] = list[i].donor;
            amounts[i] = list[i].amount;
            timestamps[i] = list[i].timestamp;
        }
    }

    /// @notice Total a specific user's contributions to a campaign
    function contributionOfDonor(uint256 campaignId, address donor) external view returns (uint256) {
        return contributionOf[campaignId][donor];
    }

    /// @notice How much is currently withdrawable by the creator
    function withdrawableAmount(uint256 campaignId) external view returns (uint256) {
        Campaign storage c = campaigns[campaignId];
        if (c.creator == address(0) || c.canceled) return 0;

        if (c.fundingType == FundingType.AllOrNothing) {
            if (block.timestamp <= c.deadline) return 0;
            if (c.totalRaised < c.goal) return 0;
        }
        return c.totalRaised - c.amountWithdrawn;
    }
}
