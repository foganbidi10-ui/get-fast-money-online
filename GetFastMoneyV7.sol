// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import "@thirdweb-dev/contracts/extension/Ownable.sol";
import "@thirdweb-dev/contracts/eip/interface/IERC20.sol";

/**
 * @title GetFastMoneyV7 - Fully Configurable Investment Platform
 * @dev A decentralized investment platform with ADMIN-MODIFIABLE parameters
 * @author Mr Prince DApp Team
 * @notice V7 IMPROVEMENTS:
 *   - ALL parameters are now modifiable by admin via setter functions
 *   - MIN_DEPOSIT, MAX_DEPOSIT, PROFIT_PERCENTAGE, DURATION, etc. can be changed
 *   - Perfect for testing and production adjustments
 *   - All V6 features maintained (gas optimization, solvency checks, deferred rewards)
 */
contract GetFastMoneyV7 is Ownable {
    IERC20 public immutable usdtToken;

    // Reentrancy protection
    uint256 private constant _NOT_ENTERED = 1;
    uint256 private constant _ENTERED = 2;
    uint256 private _status;

    // Pause functionality
    bool public paused;

    // ========== V7: ADMIN-MODIFIABLE Configuration Parameters ==========
    // Ces variables peuvent être modifiées par l'admin via des setters

    uint256 public PROFIT_PERCENTAGE = 25; // 25% profit (modifiable)
    uint256 public DURATION = 240 hours; // 10 days (modifiable)
    uint256 public MIN_DEPOSIT = 5 * 10**15; // 0.005 USDT (18 decimals)
    uint256 public MAX_DEPOSIT = 250 * 10**18; // 250 USDT (18 decimals)

    // Bonus percentages (modifiables)
    uint256 public IMMEDIATE_BONUS = 5; // 5% immediate bonus (du gain futur du filleul)
    uint256 public AUTO_REINVESTMENT = 20; // 20% auto-reinvestment (selon PDF)
    uint256 public PROGRESSIVE_BONUS_AMOUNT = 25 * 10**17; // 2.5 USDT (18 decimals)
    uint256 public PROGRESSIVE_THRESHOLD = 250 * 10**18; // 250 USDT (18 decimals)

    // Système à 5 niveaux de parrainage (CONFORME AU PDF)
    // Chaque niveau a son propre pourcentage calculé sur les GAINS (25%)
    struct ReferralLevel {
        uint256 percentage;            // % du gain du filleul
        uint256 minPersonalDeposit;    // Dépôt perso minimum requis
    }

    ReferralLevel[5] public referralLevels;

    // Admin-modifiable bonus split percentages
    uint256 public immediateBonusPercentage = 40; // 40% immediate
    uint256 public deferredBonusPercentage = 60;  // 60% deferred

    // Mode de paiement des bonus (configurable par admin)
    bool public directPaymentEnabled = false; // false = balance interne, true = envoi direct au wallet

    // Reserved funds tracking for deferred bonuses and obligations
    uint256 public reservedFunds; // Total USDT reserved for pending obligations

    // Separate accounting for deposits vs reinvestments
    uint256 public totalDeposited;   // Only real USDT deposits from users
    uint256 public totalReinvested;  // Only auto-reinvested amounts

    // Rank configuration
    struct RankConfig {
        uint256 personalInvestment;
        uint256 teamThreshold;
        uint256 bonus;
        uint256 minCycles;
    }

    RankConfig[5] public rankConfigs;

    // Investment structure
    struct Investment {
        uint256 amount;
        uint256 startTime;
        uint256 endTime;
        uint256 profit;
        bool completed;
        bool claimed;
    }

    // Deferred bonus structure
    struct DeferredBonus {
        uint256 amount;
        uint256 releaseTime;
        address fromUser;
        bool claimed;
    }

    // User structure
    struct User {
        address referrer;
        uint256 totalInvested;
        uint256 totalEarned;
        uint256 balance;
        uint256 teamInvestment;
        uint256 completedCycles;
        uint256 currentRank;
        uint256 progressiveBonus;
        uint256 immediateBonus;
        Investment[] investments;
        address[] referrals;
    }

    mapping(address => User) public users;
    mapping(address => bool) public registered;
    mapping(address => DeferredBonus[]) public deferredBonuses;

    // Array to store all registered users for easy access
    address[] public usersList;

    uint256 public totalUsers;
    uint256 public totalWithdrawn;

    // V6 FIX: Gas-optimized investment tracking with CIRCULAR BUFFER
    struct InvestmentRecord {
        address investor;
        uint256 amount;
        uint256 timestamp;
        bool isActive;
    }

    mapping(uint256 => InvestmentRecord) private recentInvestmentsCache;
    uint256 public constant MAX_RECENT_INVESTMENTS = 100;
    uint256 private cacheNextIndex; // Next position to write in circular buffer
    uint256 private cacheSize;      // Current number of items in cache (max 100)

    // Events
    event UserRegistered(address indexed user, address indexed referrer);
    event InvestmentCreated(address indexed user, uint256 amount, uint256 investmentId);
    event AutoReinvestment(address indexed user, uint256 amount, uint256 investmentId);
    event ProfitClaimed(address indexed user, uint256 amount, uint256 investmentId);
    event ReferralPaid(address indexed referrer, address indexed referred, uint256 amount);
    event ImmediateBonusPaid(address indexed referrer, address indexed referred, uint256 amount);
    event DeferredBonusCreated(address indexed referrer, address indexed referred, uint256 amount, uint256 releaseTime);
    event DeferredBonusClaimed(address indexed user, uint256 amount);
    event BonusPercentagesUpdated(uint256 immediate, uint256 deferred);
    event RankAchieved(address indexed user, uint256 rank, uint256 bonus);
    event ProgressiveBonusPaid(address indexed user, uint256 amount);
    event Withdrawal(address indexed user, uint256 amount);
    event Paused(address account);
    event Unpaused(address account);
    event FundsReserved(uint256 amount, string reason);
    event FundsReleased(uint256 amount, string reason);

    // V7: New events for parameter updates
    event ProfitPercentageUpdated(uint256 newPercentage);
    event DurationUpdated(uint256 newDuration);
    event DepositLimitsUpdated(uint256 newMin, uint256 newMax);
    event ReferralCommissionUpdated(uint256 newCommission);
    event ImmediateBonusUpdated(uint256 newBonus);
    event AutoReinvestmentUpdated(uint256 newPercentage);
    event ProgressiveBonusUpdated(uint256 newAmount, uint256 newThreshold);
    event ReferralLevelUpdated(uint256 indexed levelIndex, uint256 percentage, uint256 minDeposit);
    event DirectPaymentModeUpdated(bool enabled);

    // Modifiers
    modifier nonReentrant() {
        require(_status != _ENTERED, "ReentrancyGuard: reentrant call");
        _status = _ENTERED;
        _;
        _status = _NOT_ENTERED;
    }

    modifier whenNotPaused() {
        require(!paused, "Contract is paused");
        _;
    }

    modifier onlyRegistered() {
        require(registered[msg.sender], "User not registered");
        _;
    }

    constructor(address _usdtToken) {
        require(_usdtToken != address(0), "Invalid USDT address");
        usdtToken = IERC20(_usdtToken);
        _status = _NOT_ENTERED;
        paused = false;

        // Initialize rank configurations (can be modified later) - 18 decimals
        rankConfigs[0] = RankConfig(5 * 10**18, 1000 * 10**18, 5 * 10**18, 1);      // Rank 1
        rankConfigs[1] = RankConfig(25 * 10**18, 2500 * 10**18, 10 * 10**18, 2);    // Rank 2
        rankConfigs[2] = RankConfig(50 * 10**18, 5000 * 10**18, 25 * 10**18, 3);    // Rank 3
        rankConfigs[3] = RankConfig(100 * 10**18, 12000 * 10**18, 50 * 10**18, 4);  // Rank 4
        rankConfigs[4] = RankConfig(250 * 10**18, 25000 * 10**18, 100 * 10**18, 5); // Rank 5

        // Initialize referral levels (CONFORME AU PDF - page 1) - 18 decimals
        // Niveau 1: 15% du gain, dépôt perso min 5 USDT
        referralLevels[0] = ReferralLevel(15, 5 * 10**18);
        // Niveau 2: 5% du gain, dépôt perso min 25 USDT
        referralLevels[1] = ReferralLevel(5, 25 * 10**18);
        // Niveau 3: 3% du gain, dépôt perso min 50 USDT
        referralLevels[2] = ReferralLevel(3, 50 * 10**18);
        // Niveau 4: 2% du gain, dépôt perso min 100 USDT
        referralLevels[3] = ReferralLevel(2, 100 * 10**18);
        // Niveau 5: 1% du gain, dépôt perso min 250 USDT
        referralLevels[4] = ReferralLevel(1, 250 * 10**18);

        // Set owner via Thirdweb's Ownable
        _setupOwner(msg.sender);
    }

    /**
     * @dev Register a new user with optional referrer
     * @param _referrer Address of the referrer (optional)
     */
    function register(address _referrer) external {
        require(!registered[msg.sender], "Already registered");
        require(_referrer != msg.sender, "Cannot refer yourself");

        if (_referrer != address(0) && registered[_referrer]) {
            users[msg.sender].referrer = _referrer;
            users[_referrer].referrals.push(msg.sender);
        }

        registered[msg.sender] = true;
        usersList.push(msg.sender);
        totalUsers++;

        emit UserRegistered(msg.sender, _referrer);
    }

    /**
     * @dev Create a new investment
     * @param _amount Amount to invest in USDT (with 18 decimals)
     */
    function invest(uint256 _amount) external nonReentrant whenNotPaused onlyRegistered {
        require(_amount >= MIN_DEPOSIT && _amount <= MAX_DEPOSIT, "Invalid amount");
        require(usdtToken.transferFrom(msg.sender, address(this), _amount), "Transfer failed");

        User storage user = users[msg.sender];

        // Create investment
        uint256 profit = (_amount * PROFIT_PERCENTAGE) / 100;
        uint256 endTime = block.timestamp + DURATION;

        user.investments.push(Investment({
            amount: _amount,
            startTime: block.timestamp,
            endTime: endTime,
            profit: profit,
            completed: false,
            claimed: false
        }));

        user.totalInvested += _amount;
        totalDeposited += _amount;

        uint256 investmentId = user.investments.length - 1;
        emit InvestmentCreated(msg.sender, _amount, investmentId);

        // V6: Add to recent investments cache (gas-optimized circular buffer)
        _addToRecentInvestments(msg.sender, _amount, block.timestamp, true);

        // Reserve funds for profit obligation
        _reserveFunds(profit, "Investment profit obligation");

        // Process referral rewards with deferred bonus system
        _processReferralRewards(msg.sender, _amount, profit);

        // Update team investments up the chain
        _updateTeamInvestments(user.referrer, _amount);
    }

    /**
     * @dev Claim profit from a matured investment
     * @param _investmentId Index of the investment to claim
     */
    function claimProfit(uint256 _investmentId) external nonReentrant onlyRegistered {
        User storage user = users[msg.sender];
        require(_investmentId < user.investments.length, "Invalid investment ID");

        Investment storage investment = user.investments[_investmentId];
        require(block.timestamp >= investment.endTime, "Investment not matured");
        require(!investment.claimed, "Already claimed");

        investment.completed = true;
        investment.claimed = true;
        user.completedCycles++;

        // Release reserved funds for this profit
        _releaseFunds(investment.profit, "Claimed investment profit");

        // Calculate withdrawable amount (70% of profit)
        uint256 autoReinvestAmount = (investment.profit * AUTO_REINVESTMENT) / 100;
        uint256 withdrawableProfit = investment.profit - autoReinvestAmount;
        uint256 totalWithdrawable = investment.amount + withdrawableProfit;

        // Credit the withdrawable amount to user balance
        user.balance += totalWithdrawable;
        user.totalEarned += investment.profit;

        emit ProfitClaimed(msg.sender, totalWithdrawable, _investmentId);

        // Auto-reinvest 30%
        if (autoReinvestAmount >= MIN_DEPOSIT) {
            _autoReinvest(msg.sender, autoReinvestAmount);
        } else {
            user.balance += autoReinvestAmount;
        }

        // Check and process rank bonuses
        _processRankBonus(msg.sender);
    }

    /**
     * @dev Withdraw available balance
     * @param _amount Amount to withdraw
     */
    function withdraw(uint256 _amount) external nonReentrant onlyRegistered {
        User storage user = users[msg.sender];
        require(user.balance >= _amount, "Insufficient balance");

        user.balance -= _amount;
        totalWithdrawn += _amount;

        require(usdtToken.transfer(msg.sender, _amount), "Transfer failed");

        emit Withdrawal(msg.sender, _amount);
    }

    /**
     * @dev Claim available deferred bonuses with pagination to avoid out-of-gas
     * @param _maxBonuses Maximum number of bonuses to process (0 = all, recommended: 20-50)
     */
    function claimDeferredBonuses(uint256 _maxBonuses) external nonReentrant onlyRegistered {
        User storage user = users[msg.sender];
        uint256 totalClaimable = 0;
        uint256 bonusCount = deferredBonuses[msg.sender].length;
        uint256 processed = 0;

        // Limiter à 50 max pour éviter out-of-gas (safety)
        uint256 maxToProcess = _maxBonuses == 0 ? bonusCount : (_maxBonuses > 50 ? 50 : _maxBonuses);

        for (uint256 i = 0; i < bonusCount && processed < maxToProcess; i++) {
            DeferredBonus storage bonus = deferredBonuses[msg.sender][i];

            if (!bonus.claimed && block.timestamp >= bonus.releaseTime) {
                totalClaimable += bonus.amount;
                bonus.claimed = true;
                processed++;
            }
        }

        require(totalClaimable > 0, "No claimable deferred bonuses");

        _releaseFunds(totalClaimable, "Claimed deferred bonuses");

        user.balance += totalClaimable;
        user.totalEarned += totalClaimable;

        emit DeferredBonusClaimed(msg.sender, totalClaimable);
    }

    /**
     * @dev Process referral rewards for a new investment
     * Système à 5 niveaux CONFORME AU PDF (page 1-2)
     */
    function _processReferralRewards(address _user, uint256 _amount, uint256 _profit) internal {
        address currentReferrer = users[_user].referrer;

        // Bonus immédiat de 5% du gain futur (payé instantanément au parrain direct)
        if (currentReferrer != address(0)) {
            User storage directReferrer = users[currentReferrer];
            if (directReferrer.totalInvested >= MIN_DEPOSIT) {
                uint256 immediateBonus5Percent = (_profit * IMMEDIATE_BONUS) / 100;
                if (immediateBonus5Percent > 0) {
                    _creditUserBalance(currentReferrer, immediateBonus5Percent, "Bonus immediat 5%");
                    directReferrer.totalEarned += immediateBonus5Percent;
                    directReferrer.immediateBonus += immediateBonus5Percent;
                    emit ImmediateBonusPaid(currentReferrer, _user, immediateBonus5Percent);
                }
            }
        }

        // Parcourir les 5 niveaux de parrainage
        currentReferrer = users[_user].referrer;

        for (uint256 level = 0; level < 5 && currentReferrer != address(0); level++) {
            User storage referrerData = users[currentReferrer];

            // Vérifier si le parrain a le dépôt personnel minimum requis pour ce niveau
            if (referrerData.totalInvested >= referralLevels[level].minPersonalDeposit) {
                // Calculer le bonus sur le PROFIT (et non sur le dépôt)
                uint256 totalBonus = (_profit * referralLevels[level].percentage) / 100;

                // Répartition 40%/60% (immédiat/différé)
                uint256 immediateAmount = (totalBonus * immediateBonusPercentage) / 100;
                uint256 deferredAmount = (totalBonus * deferredBonusPercentage) / 100;

                // Payer la partie immédiate
                if (immediateAmount > 0) {
                    _creditUserBalance(currentReferrer, immediateAmount, "Referral bonus immediate");
                    referrerData.totalEarned += immediateAmount;
                    emit ReferralPaid(currentReferrer, _user, immediateAmount);
                }

                // Stocker la partie différée (libérée à la fin du cycle)
                if (deferredAmount > 0) {
                    uint256 releaseTime = block.timestamp + DURATION;
                    _reserveFunds(deferredAmount, "Deferred referral bonus");

                    deferredBonuses[currentReferrer].push(DeferredBonus({
                        amount: deferredAmount,
                        releaseTime: releaseTime,
                        fromUser: _user,
                        claimed: false
                    }));

                    emit DeferredBonusCreated(currentReferrer, _user, deferredAmount, releaseTime);
                }
            }

            // Monter au niveau suivant
            currentReferrer = referrerData.referrer;
        }
    }

    /**
     * @dev Update team investments up the referral chain
     * Limité à 5 niveaux max pour optimiser le gas (aligné avec le système de parrainage)
     */
    function _updateTeamInvestments(address _referrer, uint256 _amount) internal {
        address current = _referrer;
        uint256 depth = 0;

        // Réduit de 10 à 5 pour optimiser gas (aligné avec les 5 niveaux de parrainage)
        while (current != address(0) && depth < 5) {
            User storage referrerData = users[current];
            uint256 oldTeamInvestment = referrerData.teamInvestment;
            referrerData.teamInvestment += _amount;

            _processProgressiveBonus(current, oldTeamInvestment, referrerData.teamInvestment);

            current = referrerData.referrer;
            depth++;
        }
    }

    /**
     * @dev Process progressive bonus based on team investment milestones
     */
    function _processProgressiveBonus(address _user, uint256 _oldTeamInvestment, uint256 _newTeamInvestment) internal {
        uint256 oldBonuses = _oldTeamInvestment / PROGRESSIVE_THRESHOLD;
        uint256 newBonuses = _newTeamInvestment / PROGRESSIVE_THRESHOLD;

        if (newBonuses > oldBonuses) {
            uint256 bonusAmount = (newBonuses - oldBonuses) * PROGRESSIVE_BONUS_AMOUNT;
            _creditUserBalance(_user, bonusAmount, "Progressive bonus");

            User storage user = users[_user];
            user.totalEarned += bonusAmount;
            user.progressiveBonus += bonusAmount;

            emit ProgressiveBonusPaid(_user, bonusAmount);
        }
    }

    /**
     * @dev Process rank advancement bonuses
     * @notice User only receives bonus for the exact rank achieved, not cumulative
     */
    function _processRankBonus(address _user) internal {
        User storage user = users[_user];

        for (uint256 i = 0; i < rankConfigs.length; i++) {
            RankConfig memory rank = rankConfigs[i];

            if (user.totalInvested >= rank.personalInvestment &&
                user.teamInvestment >= rank.teamThreshold &&
                user.completedCycles >= rank.minCycles &&
                user.currentRank <= i) {

                if (user.currentRank < i + 1) {
                    user.currentRank = i + 1;
                    _creditUserBalance(_user, rank.bonus, "Rank bonus");
                    user.totalEarned += rank.bonus;

                    emit RankAchieved(_user, i + 1, rank.bonus);
                }
            }
        }
    }

    /**
     * @dev Auto-reinvest a portion of profits
     */
    function _autoReinvest(address _user, uint256 _amount) internal {
        User storage user = users[_user];

        require(user.balance >= _amount, "Insufficient balance for auto-reinvest");
        user.balance -= _amount;

        uint256 profit = (_amount * PROFIT_PERCENTAGE) / 100;
        uint256 endTime = block.timestamp + DURATION;

        user.investments.push(Investment({
            amount: _amount,
            startTime: block.timestamp,
            endTime: endTime,
            profit: profit,
            completed: false,
            claimed: false
        }));

        user.totalInvested += _amount;
        totalReinvested += _amount;

        _reserveFunds(profit, "Auto-reinvestment profit obligation");

        uint256 investmentId = user.investments.length - 1;
        emit AutoReinvestment(_user, _amount, investmentId);

        // V6: Add to recent investments cache
        _addToRecentInvestments(_user, _amount, block.timestamp, true);
    }

    /**
     * @dev Credit user balance with solvency check
     * Supporte 2 modes: balance interne OU paiement direct au wallet
     */
    function _creditUserBalance(address _user, uint256 _amount, string memory _reason) internal {
        if (directPaymentEnabled) {
            // Mode paiement direct: vérifier la solvabilité et envoyer
            uint256 contractBalance = usdtToken.balanceOf(address(this));
            uint256 availableFunds = contractBalance - reservedFunds;
            require(availableFunds >= _amount, "Insufficient contract funds for direct payment");
            require(usdtToken.transfer(_user, _amount), "Direct payment transfer failed");
        } else {
            // Mode balance interne: créditer le balance (pas besoin de vérifier la solvabilité ici)
            // Les fonds seront vérifiés au moment du withdraw
            users[_user].balance += _amount;
        }
    }

    /**
     * @dev Reserve funds for future obligations
     */
    function _reserveFunds(uint256 _amount, string memory _reason) internal {
        reservedFunds += _amount;
        emit FundsReserved(_amount, _reason);
    }

    /**
     * @dev Release reserved funds when obligation is fulfilled
     */
    function _releaseFunds(uint256 _amount, string memory _reason) internal {
        require(reservedFunds >= _amount, "Invalid release amount");
        reservedFunds -= _amount;
        emit FundsReleased(_amount, _reason);
    }

    /**
     * @dev V6 GAS OPTIMIZATION: Add investment to recent cache using CIRCULAR BUFFER
     */
    function _addToRecentInvestments(address _investor, uint256 _amount, uint256 _timestamp, bool _isActive) internal {
        // Write to current position
        recentInvestmentsCache[cacheNextIndex] = InvestmentRecord({
            investor: _investor,
            amount: _amount,
            timestamp: _timestamp,
            isActive: _isActive
        });

        // Move to next position (circular)
        cacheNextIndex = (cacheNextIndex + 1) % MAX_RECENT_INVESTMENTS;

        // Update size (max 100)
        if (cacheSize < MAX_RECENT_INVESTMENTS) {
            cacheSize++;
        }
    }

    // ========== VIEW FUNCTIONS ==========

    /**
     * @dev Get comprehensive user information
     */
    function getUserInfo(address _user) external view returns (
        address referrer,
        uint256 userTotalInvested,
        uint256 totalEarned,
        uint256 balance,
        uint256 teamInvestment,
        uint256 completedCycles,
        uint256 currentRank,
        uint256 referralsCount
    ) {
        User storage user = users[_user];
        return (
            user.referrer,
            user.totalInvested,
            user.totalEarned,
            user.balance,
            user.teamInvestment,
            user.completedCycles,
            user.currentRank,
            user.referrals.length
        );
    }

    function getUserInvestments(address _user) external view returns (Investment[] memory) {
        return users[_user].investments;
    }

    function getActiveInvestments(address _user) external view returns (Investment[] memory) {
        User storage user = users[_user];
        uint256 activeCount = 0;

        for (uint256 i = 0; i < user.investments.length; i++) {
            if (!user.investments[i].completed) {
                activeCount++;
            }
        }

        Investment[] memory activeInvestments = new Investment[](activeCount);
        uint256 index = 0;

        for (uint256 i = 0; i < user.investments.length; i++) {
            if (!user.investments[i].completed) {
                activeInvestments[index] = user.investments[i];
                index++;
            }
        }

        return activeInvestments;
    }

    function getUserReferrals(address _user) external view returns (address[] memory) {
        return users[_user].referrals;
    }

    function getContractStats() external view returns (
        uint256 _totalUsers,
        uint256 _totalDeposited,
        uint256 _totalReinvested,
        uint256 _totalWithdrawn,
        uint256 _contractBalance,
        uint256 _reservedFunds,
        uint256 _availableFunds
    ) {
        uint256 balance = usdtToken.balanceOf(address(this));
        return (
            totalUsers,
            totalDeposited,
            totalReinvested,
            totalWithdrawn,
            balance,
            reservedFunds,
            balance > reservedFunds ? balance - reservedFunds : 0
        );
    }

    function getRankConfig(uint256 _rankIndex) external view returns (RankConfig memory) {
        require(_rankIndex < rankConfigs.length, "Invalid rank index");
        return rankConfigs[_rankIndex];
    }

    function getAllUsers() external view returns (address[] memory) {
        return usersList;
    }

    function getUser(uint256 _index) external view returns (address) {
        require(_index < usersList.length, "Index out of bounds");
        return usersList[_index];
    }

    function getRecentInvestments() external view returns (
        address[] memory investors,
        uint256[] memory amounts,
        uint256[] memory timestamps,
        bool[] memory isActive
    ) {
        investors = new address[](cacheSize);
        amounts = new uint256[](cacheSize);
        timestamps = new uint256[](cacheSize);
        isActive = new bool[](cacheSize);

        if (cacheSize < MAX_RECENT_INVESTMENTS) {
            for (uint256 i = 0; i < cacheSize; i++) {
                InvestmentRecord memory record = recentInvestmentsCache[i];
                investors[i] = record.investor;
                amounts[i] = record.amount;
                timestamps[i] = record.timestamp;
                isActive[i] = record.isActive;
            }
        } else {
            for (uint256 i = 0; i < MAX_RECENT_INVESTMENTS; i++) {
                uint256 actualIndex = (cacheNextIndex + i) % MAX_RECENT_INVESTMENTS;
                InvestmentRecord memory record = recentInvestmentsCache[actualIndex];
                investors[i] = record.investor;
                amounts[i] = record.amount;
                timestamps[i] = record.timestamp;
                isActive[i] = record.isActive;
            }
        }

        return (investors, amounts, timestamps, isActive);
    }

    function getUserDeferredBonuses(address _user) external view returns (
        uint256[] memory amounts,
        uint256[] memory releaseTimes,
        address[] memory fromUsers,
        bool[] memory claimed
    ) {
        uint256 bonusCount = deferredBonuses[_user].length;

        amounts = new uint256[](bonusCount);
        releaseTimes = new uint256[](bonusCount);
        fromUsers = new address[](bonusCount);
        claimed = new bool[](bonusCount);

        for (uint256 i = 0; i < bonusCount; i++) {
            DeferredBonus storage bonus = deferredBonuses[_user][i];
            amounts[i] = bonus.amount;
            releaseTimes[i] = bonus.releaseTime;
            fromUsers[i] = bonus.fromUser;
            claimed[i] = bonus.claimed;
        }

        return (amounts, releaseTimes, fromUsers, claimed);
    }

    /**
     * @dev Get all investments from all users for public display (paginated)
     * @param _offset Starting index
     * @param _limit Maximum number of investments to return
     */
    function getAllInvestments(uint256 _offset, uint256 _limit) external view returns (
        address[] memory investors,
        uint256[] memory amounts,
        uint256[] memory startTimes,
        uint256[] memory endTimes,
        uint256[] memory profits,
        bool[] memory completed,
        bool[] memory claimed
    ) {
        // Count total investments across all users
        uint256 totalInvestmentCount = 0;
        for (uint256 i = 0; i < usersList.length; i++) {
            totalInvestmentCount += users[usersList[i]].investments.length;
        }

        // Adjust limit if it exceeds remaining items
        uint256 remaining = totalInvestmentCount > _offset ? totalInvestmentCount - _offset : 0;
        uint256 actualLimit = _limit > remaining ? remaining : _limit;

        // Initialize arrays
        investors = new address[](actualLimit);
        amounts = new uint256[](actualLimit);
        startTimes = new uint256[](actualLimit);
        endTimes = new uint256[](actualLimit);
        profits = new uint256[](actualLimit);
        completed = new bool[](actualLimit);
        claimed = new bool[](actualLimit);

        // Collect investments
        uint256 currentIndex = 0;
        uint256 resultIndex = 0;

        for (uint256 i = 0; i < usersList.length && resultIndex < actualLimit; i++) {
            address userAddr = usersList[i];
            Investment[] storage userInvestments = users[userAddr].investments;

            for (uint256 j = 0; j < userInvestments.length && resultIndex < actualLimit; j++) {
                if (currentIndex >= _offset) {
                    Investment storage inv = userInvestments[j];
                    investors[resultIndex] = userAddr;
                    amounts[resultIndex] = inv.amount;
                    startTimes[resultIndex] = inv.startTime;
                    endTimes[resultIndex] = inv.endTime;
                    profits[resultIndex] = inv.profit;
                    completed[resultIndex] = inv.completed;
                    claimed[resultIndex] = inv.claimed;
                    resultIndex++;
                }
                currentIndex++;
            }
        }

        return (investors, amounts, startTimes, endTimes, profits, completed, claimed);
    }

    function getClaimableDeferredBonus(address _user) external view returns (uint256 claimableAmount, uint256 pendingAmount) {
        uint256 bonusCount = deferredBonuses[_user].length;

        for (uint256 i = 0; i < bonusCount; i++) {
            DeferredBonus storage bonus = deferredBonuses[_user][i];

            if (!bonus.claimed) {
                if (block.timestamp >= bonus.releaseTime) {
                    claimableAmount += bonus.amount;
                } else {
                    pendingAmount += bonus.amount;
                }
            }
        }

        return (claimableAmount, pendingAmount);
    }

    function getBonusPercentages() external view returns (uint256 immediate, uint256 deferred) {
        return (immediateBonusPercentage, deferredBonusPercentage);
    }

    function getCacheInfo() external view returns (uint256 nextIndex, uint256 currentSize, uint256 maxSize) {
        return (cacheNextIndex, cacheSize, MAX_RECENT_INVESTMENTS);
    }

    // ========== V7: ADMIN SETTER FUNCTIONS ==========
    // Toutes les variables peuvent être modifiées par l'admin

    /**
     * @dev Set profit percentage
     * @param _percentage New profit percentage (e.g., 25 for 25%)
     */
    function setProfitPercentage(uint256 _percentage) external onlyOwner {
        require(_percentage > 0 && _percentage <= 100, "Invalid percentage");
        PROFIT_PERCENTAGE = _percentage;
        emit ProfitPercentageUpdated(_percentage);
    }

    /**
     * @dev Set investment duration
     * @param _duration New duration in seconds
     */
    function setDuration(uint256 _duration) external onlyOwner {
        require(_duration > 0, "Invalid duration");
        DURATION = _duration;
        emit DurationUpdated(_duration);
    }

    /**
     * @dev Set min and max deposit limits
     * @param _min Minimum deposit amount (with 18 decimals)
     * @param _max Maximum deposit amount (with 18 decimals)
     */
    function setDepositLimits(uint256 _min, uint256 _max) external onlyOwner {
        require(_min > 0 && _min <= _max, "Invalid limits");
        MIN_DEPOSIT = _min;
        MAX_DEPOSIT = _max;
        emit DepositLimitsUpdated(_min, _max);
    }

    /**
     * @dev Set referral commission percentage - DEPRECATED (utiliser setReferralLevel maintenant)
     * @param _commission New commission percentage
     */
    function setReferralCommission(uint256 _commission) external onlyOwner {
        // Cette fonction est conservée pour compatibilité mais ne fait plus rien
        // Utiliser setReferralLevel à la place
        emit ReferralCommissionUpdated(_commission);
    }

    /**
     * @dev Set immediate bonus percentage
     * @param _bonus New immediate bonus percentage
     */
    function setImmediateBonus(uint256 _bonus) external onlyOwner {
        require(_bonus <= 100, "Invalid bonus");
        IMMEDIATE_BONUS = _bonus;
        emit ImmediateBonusUpdated(_bonus);
    }

    /**
     * @dev Set auto-reinvestment percentage
     * @param _percentage New auto-reinvestment percentage
     */
    function setAutoReinvestment(uint256 _percentage) external onlyOwner {
        require(_percentage <= 100, "Invalid percentage");
        AUTO_REINVESTMENT = _percentage;
        emit AutoReinvestmentUpdated(_percentage);
    }

    /**
     * @dev Set progressive bonus amount and threshold
     * @param _amount Bonus amount per threshold
     * @param _threshold Team investment threshold
     */
    function setProgressiveBonus(uint256 _amount, uint256 _threshold) external onlyOwner {
        require(_amount > 0 && _threshold > 0, "Invalid values");
        PROGRESSIVE_BONUS_AMOUNT = _amount;
        PROGRESSIVE_THRESHOLD = _threshold;
        emit ProgressiveBonusUpdated(_amount, _threshold);
    }

    /**
     * @dev Toggle direct payment mode (balance interne vs paiement direct au wallet)
     * @param _enabled true = paiement direct, false = balance interne
     */
    function setDirectPaymentMode(bool _enabled) external onlyOwner {
        directPaymentEnabled = _enabled;
        emit DirectPaymentModeUpdated(_enabled);
    }

    /**
     * @dev Update bonus percentages (immediate vs deferred split)
     */
    function updateBonusPercentages(uint256 _immediate, uint256 _deferred) external onlyOwner {
        require(_immediate + _deferred == 100, "Must total 100%");
        require(_immediate <= 100 && _deferred <= 100, "Invalid percentages");

        immediateBonusPercentage = _immediate;
        deferredBonusPercentage = _deferred;

        emit BonusPercentagesUpdated(_immediate, _deferred);
    }

    /**
     * @dev Update rank configuration
     */
    function updateRankConfig(
        uint256 _rankIndex,
        uint256 _personalInvestment,
        uint256 _teamThreshold,
        uint256 _bonus,
        uint256 _minCycles
    ) external onlyOwner {
        require(_rankIndex < rankConfigs.length, "Invalid rank index");
        rankConfigs[_rankIndex] = RankConfig(_personalInvestment, _teamThreshold, _bonus, _minCycles);
    }

    /**
     * @dev Update a specific referral level configuration
     * @param _levelIndex Level index (0-4)
     * @param _percentage Percentage of profit for this level (e.g., 15 for 15%)
     * @param _minDeposit Minimum personal deposit required (with 18 decimals)
     */
    function setReferralLevel(
        uint256 _levelIndex,
        uint256 _percentage,
        uint256 _minDeposit
    ) external onlyOwner {
        require(_levelIndex < 5, "Invalid level index");
        require(_percentage <= 100, "Invalid percentage");
        require(_minDeposit > 0, "Invalid minimum deposit");

        referralLevels[_levelIndex] = ReferralLevel(_percentage, _minDeposit);
        emit ReferralLevelUpdated(_levelIndex, _percentage, _minDeposit);
    }

    /**
     * @dev Update all 5 referral levels at once
     */
    function setAllReferralLevels(
        uint256[5] memory _percentages,
        uint256[5] memory _minDeposits
    ) external onlyOwner {
        for (uint256 i = 0; i < 5; i++) {
            require(_percentages[i] <= 100, "Invalid percentage");
            require(_minDeposits[i] > 0, "Invalid minimum deposit");
            referralLevels[i] = ReferralLevel(_percentages[i], _minDeposits[i]);
            emit ReferralLevelUpdated(i, _percentages[i], _minDeposits[i]);
        }
    }

    /**
     * @dev Pause contract operations
     */
    function pause() external onlyOwner {
        paused = true;
        emit Paused(msg.sender);
    }

    /**
     * @dev Unpause contract operations
     */
    function unpause() external onlyOwner {
        paused = false;
        emit Unpaused(msg.sender);
    }

    /**
     * @dev Emergency withdrawal for admin
     */
    function emergencyWithdraw(uint256 _amount) external onlyOwner {
        require(usdtToken.transfer(owner(), _amount), "Transfer failed");
    }

    /**
     * @dev Required by Thirdweb Ownable
     */
    function _canSetOwner() internal view virtual override returns (bool) {
        return msg.sender == owner();
    }
}
