-- This script must be run in SQLCMD mode (SSMS: Query menu > SQLCMD Mode) so the
-- $(...) references below are replaced. ALL THREE variables below MUST be supplied
-- via -v (or SQLCMD > Edit Variables in SSMS) — do NOT add :setvar defaults for
-- them here: sqlcmd gives :setvar unconditional priority over -v, so a default
-- defined in-script would silently override whatever the caller passes in,
-- with no warning. That exact bug previously caused every secret in this script
-- to silently deploy as the literal placeholder text instead of the real value
-- supplied on the command line.
--   sqlcmd -S your-server.database.windows.net -d SuezCanalAuthorityBank -U <admin login> -P "<admin password>" -i schema-azure.sql -v MasterKeyPassword="..." NationalIDPepper="..." WebAppServicePassword="..."

-- Azure SQL Database variant: no CREATE DATABASE / USE / sp_configure needed —
-- create the empty database via the Azure Portal first (as SuezCanalAuthorityBank),
-- then connect directly to it and run this script. Every database on Azure SQL
-- Database is already a contained database, so WebAppServiceUser (Step 14.6)
-- works with no extra setup.

-- Required for the filtered indexes used later (UQ_CustomerAccount_OnePrimaryPerAccount,
-- the Step 12 indexes with WHERE clauses) — without these exact settings, CREATE INDEX
-- fails with "SET options are incorrect" (error 1934). These are session-level and
-- apply for the rest of this script regardless of GO batches.
SET ANSI_NULLS ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET QUOTED_IDENTIFIER ON;
SET NUMERIC_ROUNDABORT OFF;
GO

-- Step 1.1: Encryption infrastructure for sensitive PII (e.g. NationalID).
CREATE MASTER KEY ENCRYPTION BY PASSWORD = '$(MasterKeyPassword)';
GO

CREATE CERTIFICATE CustomerDataCert
    WITH SUBJECT = 'Encrypts sensitive customer PII (NationalID)';
GO

-- BACKUP CERTIFICATE ... TO FILE is not supported on Azure SQL Database (no
-- filesystem access — this is a fully managed PaaS service). Azure's own
-- automated backups / geo-redundancy already cover this database including its
-- certificates and keys, which is what a manual cert backup protects against on
-- box SQL Server. If you ever need to export this certificate to move the
-- encrypted data to a different server, that requires a different, binary-based
-- export (querying sys.certificates / CERTPROPERTY) — out of scope here.

CREATE SYMMETRIC KEY CustomerDataKey
    WITH ALGORITHM = AES_256
    ENCRYPTION BY CERTIFICATE CustomerDataCert;
GO

-- Step 1.2: Peppered hash for NationalIDHash (uniqueness + lookup without decrypting).
-- Plain HASHBYTES('SHA2_256', NationalID) is NOT enough on its own: Egyptian
-- National IDs are low-entropy structured values (century + birth date +
-- governorate + sequence), so an unsalted hash is rainbow-table-able in hours.
-- Concatenating a secret pepper (never stored in this database, supplied only at
-- deploy time) before hashing means an attacker who only obtains a data/backup
-- dump cannot rebuild the rainbow table. A full compromise that also exposes this
-- function's definition still defeats it — this is defense-in-depth, not a
-- substitute for restricting who can read backups/object definitions.
CREATE FUNCTION fn_HashNationalID (@NationalID VARCHAR(20))
RETURNS BINARY(32)
WITH SCHEMABINDING
AS
BEGIN
    RETURN HASHBYTES('SHA2_256', CONVERT(VARCHAR(50), '$(NationalIDPepper)') + @NationalID);
END;
GO

-- Step 2.1: SecurityQuestion Reference Table
CREATE TABLE SecurityQuestion (
    SecurityQuestionID   INT           NOT NULL    IDENTITY(1,1),
    QuestionText         NVARCHAR(200) NOT NULL,  
    CreatedAt            DATETIME2     NOT NULL    DEFAULT SYSUTCDATETIME(),
    
    CONSTRAINT PK_SecurityQuestion PRIMARY KEY CLUSTERED (SecurityQuestionID ASC),
    CONSTRAINT UQ_SecurityQuestion_QuestionText UNIQUE (QuestionText)
);

-- Step 2.2: TransactionType Reference Table
CREATE TABLE TransactionType (
    TransactionTypeID     INT           NOT NULL    IDENTITY(1,1),
    TransactionTypeName   NVARCHAR(50)  NOT NULL,   -- مثال: إيداع، سحب، تحويل
    TransactionFeeAmount  DECIMAL(10,2) NULL,       -- رسوم العملية إن وجدت
    CreatedAt             DATETIME2     NOT NULL    DEFAULT SYSUTCDATETIME(),
    
    CONSTRAINT PK_TransactionType PRIMARY KEY CLUSTERED (TransactionTypeID ASC),
    CONSTRAINT UQ_TransactionType_Name UNIQUE (TransactionTypeName)
);

-- Step 2.3: FailedTransactionErrorType Reference Table
CREATE TABLE FailedTransactionErrorType (
    FailedTransactionErrorTypeID   INT            NOT NULL    IDENTITY(1,1),
    ErrorTypeName                  NVARCHAR(50)   NOT NULL,   
    ErrorDescription               NVARCHAR(200)  NOT NULL,  
    CreatedAt                      DATETIME2      NOT NULL    DEFAULT SYSUTCDATETIME(),
    
    CONSTRAINT PK_FailedTransactionErrorType PRIMARY KEY CLUSTERED (FailedTransactionErrorTypeID ASC),
    CONSTRAINT UQ_FailedTransactionErrorType_Name UNIQUE (ErrorTypeName)
);

-- Step 2.4: SavingsInterestRate Reference Table
CREATE TABLE SavingsInterestRate (
    InterestSavingsRateID     INT             NOT NULL    IDENTITY(1,1),
    InterestRateValue         DECIMAL(5,2)    NOT NULL,  
    InterestRateDescription   NVARCHAR(100)   NOT NULL,  
    IsActive                  BIT             NOT NULL    DEFAULT 1,  
    EffectiveDate             DATE            NOT NULL    DEFAULT CAST(GETDATE() AS DATE),
    CreatedAt                 DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    
    CONSTRAINT PK_SavingsInterestRate PRIMARY KEY CLUSTERED (InterestSavingsRateID ASC)
);

-- Step 3.1: Customer Entity Table
CREATE TABLE Customer (
    CustomerID          INT             NOT NULL    IDENTITY(1000,1),  
    FirstName           NVARCHAR(50)    NOT NULL,
    LastName            NVARCHAR(50)    NOT NULL,
    DateOfBirth         DATE            NOT NULL,
    Email               NVARCHAR(100)   NOT NULL,
    PhoneNumber         NVARCHAR(20)    NOT NULL,
    AddressLine1        NVARCHAR(100)   NOT NULL,
    AddressLine2        NVARCHAR(100)   NULL,
    City                NVARCHAR(50)    NOT NULL,
    Country             NVARCHAR(50)    NOT NULL,
    PostalCode          NVARCHAR(20)    NULL,
    NationalIDEncrypted VARBINARY(256)  NOT NULL,  -- Encrypted at rest via CustomerDataKey
    NationalIDHash      BINARY(32)      NOT NULL,  -- SHA2_256, deterministic: enables uniqueness + lookup without decrypting
    IsActive            BIT             NOT NULL    DEFAULT 1,
    CreatedAt           DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    UpdatedAt           DATETIME2       NULL,      
    
    CONSTRAINT PK_Customer PRIMARY KEY CLUSTERED (CustomerID ASC),
    CONSTRAINT UQ_Customer_Email UNIQUE NONCLUSTERED (Email ASC),
    CONSTRAINT UQ_Customer_NationalIDHash UNIQUE NONCLUSTERED (NationalIDHash ASC),
    CONSTRAINT CHK_Customer_DateOfBirth CHECK (DateOfBirth <= DATEADD(YEAR, -18, CAST(GETDATE() AS DATE))) 
);

-- Step 3.1.1: Audit trail for NationalID decryption. This does not prevent
-- someone with EXECUTE from looping over every CustomerID, but it makes that
-- pattern visible after the fact. True prevention (rate limiting) belongs at the
-- application/gateway layer, not in T-SQL.
CREATE TABLE NationalIDAccessLog (
    NationalIDAccessLogID   INT             NOT NULL    IDENTITY(1,1),
    CustomerID              INT             NOT NULL,
    AccessedBy              NVARCHAR(128)   NOT NULL,
    AccessedAt              DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),

    CONSTRAINT PK_NationalIDAccessLog PRIMARY KEY CLUSTERED (NationalIDAccessLogID ASC),
    CONSTRAINT FK_NationalIDAccessLog_Customer FOREIGN KEY (CustomerID) REFERENCES Customer(CustomerID)
);
GO

CREATE PROCEDURE usp_GetCustomerNationalID
    @CustomerID INT
WITH EXECUTE AS OWNER
AS
BEGIN
    SET NOCOUNT ON;

    INSERT INTO NationalIDAccessLog (CustomerID, AccessedBy)
    VALUES (@CustomerID, ORIGINAL_LOGIN());

    OPEN SYMMETRIC KEY CustomerDataKey DECRYPTION BY CERTIFICATE CustomerDataCert;

    SELECT
        CustomerID,
        CONVERT(VARCHAR(20), DECRYPTBYKEY(NationalIDEncrypted)) AS NationalID
    FROM Customer
    WHERE CustomerID = @CustomerID;

    CLOSE SYMMETRIC KEY CustomerDataKey;
END;
GO

-- Step 3.1.2: Admin customer creation. WebAppService has no direct INSERT on
-- Customer (see Step 14.6) — this is the only path, so NationalID always goes
-- through proper encryption/hashing instead of the app writing raw bytes.
CREATE PROCEDURE usp_AdminCreateCustomer
    @FirstName      NVARCHAR(50),
    @LastName       NVARCHAR(50),
    @DateOfBirth    DATE,
    @Email          NVARCHAR(100),
    @PhoneNumber    NVARCHAR(20),
    @AddressLine1   NVARCHAR(100),
    @AddressLine2   NVARCHAR(100) = NULL,
    @City           NVARCHAR(50),
    @Country        NVARCHAR(50),
    @PostalCode     NVARCHAR(20) = NULL,
    @NationalID     VARCHAR(20)
WITH EXECUTE AS OWNER
AS
BEGIN
    SET NOCOUNT ON;

    OPEN SYMMETRIC KEY CustomerDataKey DECRYPTION BY CERTIFICATE CustomerDataCert;

    INSERT INTO Customer (
        FirstName, LastName, DateOfBirth, Email, PhoneNumber,
        AddressLine1, AddressLine2, City, Country, PostalCode,
        NationalIDEncrypted, NationalIDHash
    )
    VALUES (
        @FirstName, @LastName, @DateOfBirth, @Email, @PhoneNumber,
        @AddressLine1, @AddressLine2, @City, @Country, @PostalCode,
        ENCRYPTBYKEY(KEY_GUID('CustomerDataKey'), @NationalID), dbo.fn_HashNationalID(@NationalID)
    );

    CLOSE SYMMETRIC KEY CustomerDataKey;

    SELECT SCOPE_IDENTITY() AS CustomerID;
END;
GO

-- Step 3.2: Employee Entity Table
CREATE TABLE Employee (
    EmployeeID          INT             NOT NULL    IDENTITY(2000,1),  
    FirstName           NVARCHAR(50)    NOT NULL,
    LastName            NVARCHAR(50)    NOT NULL,
    DateOfBirth         DATE            NOT NULL,
    Email               NVARCHAR(100)   NOT NULL,
    PhoneNumber         NVARCHAR(20)    NOT NULL,
    HireDate            DATE            NOT NULL,
    Position            NVARCHAR(50)    NOT NULL,  
    Department          NVARCHAR(50)    NOT NULL,
    IsActive            BIT             NOT NULL    DEFAULT 1,        
    CreatedAt           DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    UpdatedAt           DATETIME2       NULL,
    
    CONSTRAINT PK_Employee PRIMARY KEY CLUSTERED (EmployeeID ASC),
    CONSTRAINT UQ_Employee_Email UNIQUE NONCLUSTERED (Email ASC),
    CONSTRAINT CHK_Employee_DateOfBirth CHECK (DateOfBirth <= DATEADD(YEAR, -18, CAST(GETDATE() AS DATE))),
    CONSTRAINT CHK_Employee_HireDate CHECK (
        HireDate <= CAST(SYSUTCDATETIME() AS DATE)
        AND HireDate >= DATEADD(YEAR, 18, DateOfBirth)
    )
);

-- Step 3.3: AccountType Reference Table
CREATE TABLE AccountType (
    AccountTypeID       INT             NOT NULL    IDENTITY(1,1),
    AccountTypeName     NVARCHAR(50)    NOT NULL,   
    AllowsOverdraft     BIT             NOT NULL    DEFAULT 0,   
    CreatedAt           DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    
    CONSTRAINT PK_AccountType PRIMARY KEY CLUSTERED (AccountTypeID ASC),
    CONSTRAINT UQ_AccountType_Name UNIQUE (AccountTypeName)
);

-- Step 3.4: AccountStatus Reference Table
CREATE TABLE AccountStatus (
    AccountStatusID     INT             NOT NULL    IDENTITY(1,1),
    StatusName          NVARCHAR(50)    NOT NULL,   
    AllowsTransactions  BIT             NOT NULL    DEFAULT 1,   
    CreatedAt           DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    
    CONSTRAINT PK_AccountStatus PRIMARY KEY CLUSTERED (AccountStatusID ASC),
    CONSTRAINT UQ_AccountStatus_Name UNIQUE (StatusName)
);

-- Step 3.4.1: Function used by Account's balance CHECK constraint.
-- A negative balance is only valid when the account's AccountType permits overdraft.
GO

CREATE FUNCTION fn_IsBalanceValidForAccountType (
    @AccountTypeID INT,
    @CurrentBalance DECIMAL(18,2)
)
RETURNS BIT
AS
BEGIN
    DECLARE @IsValid BIT;

    IF @CurrentBalance >= 0
        SET @IsValid = 1;
    ELSE
        SELECT @IsValid = CASE WHEN AllowsOverdraft = 1 THEN 1 ELSE 0 END
        FROM AccountType
        WHERE AccountTypeID = @AccountTypeID;

    RETURN ISNULL(@IsValid, 0);
END;
GO

-- Step 3.5 (Corrected): Create Account Table
CREATE TABLE Account (
    AccountID               INT                 NOT NULL    IDENTITY(100000,1),
    CustomerID              INT                 NOT NULL,
    AccountTypeID           INT                 NOT NULL,
    AccountStatusID         INT                 NOT NULL,
    CurrentBalance          DECIMAL(18,2)       NOT NULL    DEFAULT 0.00,
    InterestSavingsRateID   INT                 NULL,
    OpenedDate              DATE                NOT NULL    DEFAULT CAST(GETDATE() AS DATE),
    ClosedDate              DATE                NULL,
    CreatedAt               DATETIME2           NOT NULL    DEFAULT SYSUTCDATETIME(),
    UpdatedAt               DATETIME2           NULL,
    
    CONSTRAINT PK_Account PRIMARY KEY CLUSTERED (AccountID ASC),
    CONSTRAINT FK_Account_Customer FOREIGN KEY (CustomerID) REFERENCES Customer(CustomerID),
    CONSTRAINT FK_Account_AccountType FOREIGN KEY (AccountTypeID) REFERENCES AccountType(AccountTypeID),
    CONSTRAINT FK_Account_AccountStatus FOREIGN KEY (AccountStatusID) REFERENCES AccountStatus(AccountStatusID),
    CONSTRAINT FK_Account_SavingsInterestRate FOREIGN KEY (InterestSavingsRateID) REFERENCES SavingsInterestRate(InterestSavingsRateID),
    CONSTRAINT CHK_Account_CurrentBalance_OverdraftAware CHECK (dbo.fn_IsBalanceValidForAccountType(AccountTypeID, CurrentBalance) = 1)
);

-- Step 4.1: UserLogin Entity Table
CREATE TABLE UserLogin (
    UserLoginID         INT             NOT NULL    IDENTITY(1,1),
    Username            NVARCHAR(50)    NOT NULL,
    PasswordHash        NVARCHAR(255)   NOT NULL,  
    LoginType           CHAR(1)         NOT NULL,   
    CustomerID          INT             NULL,
    EmployeeID          INT             NULL,
    IsActive            BIT             NOT NULL    DEFAULT 1,
    LastLoginDate       DATETIME2       NULL,
    FailedLoginAttempts SMALLINT        NOT NULL    DEFAULT 0,
    LockoutEndDate      DATETIME2       NULL,
    CreatedAt           DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    UpdatedAt           DATETIME2       NULL,
    
    CONSTRAINT PK_UserLogin PRIMARY KEY CLUSTERED (UserLoginID ASC),
    CONSTRAINT UQ_UserLogin_Username UNIQUE NONCLUSTERED (Username ASC),
    CONSTRAINT FK_UserLogin_Customer FOREIGN KEY (CustomerID) REFERENCES Customer(CustomerID),
    CONSTRAINT FK_UserLogin_Employee FOREIGN KEY (EmployeeID) REFERENCES Employee(EmployeeID),
    CONSTRAINT CHK_UserLogin_LoginType CHECK (LoginType IN ('C', 'E')),
    CONSTRAINT CHK_UserLogin_CustomerOrEmployee CHECK (
        (LoginType = 'C' AND CustomerID IS NOT NULL AND EmployeeID IS NULL) OR
        (LoginType = 'E' AND EmployeeID IS NOT NULL AND CustomerID IS NULL)
    )
);

-- Step 4.2: UserSecurityAnswer Table
CREATE TABLE UserSecurityAnswer (
    UserSecurityAnswerID    INT             NOT NULL    IDENTITY(1,1),
    UserLoginID             INT             NOT NULL,
    SecurityQuestionID      INT             NOT NULL,
    AnswerHash              NVARCHAR(255)   NOT NULL,   
    CreatedAt               DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    UpdatedAt               DATETIME2       NULL,
    
    CONSTRAINT PK_UserSecurityAnswer PRIMARY KEY CLUSTERED (UserSecurityAnswerID ASC),
    CONSTRAINT FK_UserSecurityAnswer_UserLogin FOREIGN KEY (UserLoginID) REFERENCES UserLogin(UserLoginID),
    CONSTRAINT FK_UserSecurityAnswer_SecurityQuestion FOREIGN KEY (SecurityQuestionID) REFERENCES SecurityQuestion(SecurityQuestionID),
    CONSTRAINT UQ_UserSecurityAnswer_User_Question UNIQUE NONCLUSTERED (UserLoginID ASC, SecurityQuestionID ASC) 
);

-- Step 4.3: LoginErrorLog Table
CREATE TABLE LoginErrorLog (
    ErrorLogID          INT             NOT NULL    IDENTITY(1,1),
    UsernameAttempted   NVARCHAR(50)    NOT NULL,   -- The username that was tried
    AttemptedAt         DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    IPAddress           NVARCHAR(45)    NULL,       -- Supports IPv4 and IPv6
    HostName            NVARCHAR(100)   NULL,
    FailureReason       NVARCHAR(100)   NULL,       -- e.g., 'Invalid password', 'Account locked'
    UserLoginID         INT             NULL,       -- If the username exists, link to the user
    
    CONSTRAINT PK_LoginErrorLog PRIMARY KEY CLUSTERED (ErrorLogID ASC),
    CONSTRAINT FK_LoginErrorLog_UserLogin FOREIGN KEY (UserLoginID) REFERENCES UserLogin(UserLoginID)
);

-- Step 5.1: Transaction Core Table
CREATE TABLE [Transaction] (
    TransactionID           INT                 NOT NULL    IDENTITY(1,1),
    AccountID               INT                 NOT NULL,
    TransactionTypeID       INT                 NOT NULL,
    TransactionDate         DATETIME2           NOT NULL    DEFAULT SYSUTCDATETIME(),
    Amount                  DECIMAL(18,2)       NOT NULL,   -- Positive = Credit, Negative = Debit (or vice versa based on type)
    PreviousBalance         DECIMAL(18,2)       NOT NULL,   -- Balance before transaction
    NewBalance              DECIMAL(18,2)       NOT NULL,   -- Balance after transaction
    Description             NVARCHAR(255)       NULL,
    ReferenceNumber         NVARCHAR(50)        NULL,       -- External reference (e.g., check number)
    CustomerID              INT                 NULL,       -- Customer initiating (if self-service)
    EmployeeID              INT                 NULL,       -- Employee processing (if branch)
    UserLoginID             INT                 NULL,       -- User login used (if online)
    IsSuccessful            BIT                 NOT NULL    DEFAULT 1,  -- 1 = Completed, 0 = Failed/Reversed
    CreatedAt               DATETIME2           NOT NULL    DEFAULT SYSUTCDATETIME(),
    
    CONSTRAINT PK_Transaction PRIMARY KEY CLUSTERED (TransactionID ASC),
    CONSTRAINT FK_Transaction_Account FOREIGN KEY (AccountID) REFERENCES Account(AccountID),
    CONSTRAINT FK_Transaction_TransactionType FOREIGN KEY (TransactionTypeID) REFERENCES TransactionType(TransactionTypeID),
    CONSTRAINT FK_Transaction_Customer FOREIGN KEY (CustomerID) REFERENCES Customer(CustomerID),
    CONSTRAINT FK_Transaction_Employee FOREIGN KEY (EmployeeID) REFERENCES Employee(EmployeeID),
    CONSTRAINT FK_Transaction_UserLogin FOREIGN KEY (UserLoginID) REFERENCES UserLogin(UserLoginID),
    CONSTRAINT CHK_Transaction_AmountNotZero CHECK (Amount <> 0),
    CONSTRAINT CHK_Transaction_BalanceSequence CHECK (NewBalance = PreviousBalance + Amount)   -- Ensures arithmetic consistency
);

-- Step 5.2: FailedTransactionLog Table
CREATE TABLE FailedTransactionLog (
    FailedTransactionID         INT                 NOT NULL    IDENTITY(1,1),
    AccountID                   INT                 NOT NULL,
    DestinationAccountID        INT                 NULL,       -- Set only for failed Transfer attempts
    TransactionTypeID           INT                 NOT NULL,
    FailedTransactionErrorTypeID INT                NOT NULL,
    AttemptedAt                 DATETIME2           NOT NULL    DEFAULT SYSUTCDATETIME(),
    Amount                      DECIMAL(18,2)       NOT NULL,
    CurrentBalanceAtAttempt     DECIMAL(18,2)       NOT NULL,   -- Balance before attempted transaction
    Description                 NVARCHAR(255)       NULL,
    CustomerID                  INT                 NULL,
    EmployeeID                  INT                 NULL,
    UserLoginID                 INT                 NULL,
    ErrorDetailsXML             XML                 NULL,       -- Store additional error details as XML
    Resolved                    BIT                 NOT NULL    DEFAULT 0,  -- Has issue been addressed?
    CreatedAt                   DATETIME2           NOT NULL    DEFAULT SYSUTCDATETIME(),
    
    CONSTRAINT PK_FailedTransactionLog PRIMARY KEY CLUSTERED (FailedTransactionID ASC),
    CONSTRAINT FK_FailedTransactionLog_Account FOREIGN KEY (AccountID) REFERENCES Account(AccountID),
    CONSTRAINT FK_FailedTransactionLog_DestinationAccount FOREIGN KEY (DestinationAccountID) REFERENCES Account(AccountID),
    CONSTRAINT FK_FailedTransactionLog_TransactionType FOREIGN KEY (TransactionTypeID) REFERENCES TransactionType(TransactionTypeID),
    CONSTRAINT FK_FailedTransactionLog_FailedTransactionErrorType FOREIGN KEY (FailedTransactionErrorTypeID) REFERENCES FailedTransactionErrorType(FailedTransactionErrorTypeID),
    CONSTRAINT FK_FailedTransactionLog_Customer FOREIGN KEY (CustomerID) REFERENCES Customer(CustomerID),
    CONSTRAINT FK_FailedTransactionLog_Employee FOREIGN KEY (EmployeeID) REFERENCES Employee(EmployeeID),
    CONSTRAINT FK_FailedTransactionLog_UserLogin FOREIGN KEY (UserLoginID) REFERENCES UserLogin(UserLoginID)
);

-- Step 5.3: OverdraftLog Table
CREATE TABLE OverdraftLog (
    OverdraftLogID          INT             NOT NULL    IDENTITY(1,1),
    AccountID               INT             NOT NULL,
    TransactionID           INT             NOT NULL,   -- The transaction that triggered overdraft
    OverdraftDate           DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    OverdraftAmount         DECIMAL(18,2)   NOT NULL,   -- Amount below zero (positive value)
    BalanceAfterOverdraft   DECIMAL(18,2)   NOT NULL,   -- Account balance after transaction (negative)
    ClearedDate             DATETIME2       NULL,       -- When overdraft was repaid
    InterestApplied         DECIMAL(18,2)   NULL,       -- Interest charged on overdraft
    CreatedAt               DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    
    CONSTRAINT PK_OverdraftLog PRIMARY KEY CLUSTERED (OverdraftLogID ASC),
    CONSTRAINT FK_OverdraftLog_Account FOREIGN KEY (AccountID) REFERENCES Account(AccountID),
    CONSTRAINT FK_OverdraftLog_Transaction FOREIGN KEY (TransactionID) REFERENCES [Transaction](TransactionID),
    CONSTRAINT CHK_OverdraftAmount_Positive CHECK (OverdraftAmount > 0)
);

-- Step 6.1: CustomerAccount Junction Table (Joint Accounts Support)
CREATE TABLE CustomerAccount (
    CustomerAccountID       INT             NOT NULL    IDENTITY(1,1),
    AccountID               INT             NOT NULL,
    CustomerID              INT             NOT NULL,
    RelationshipType        NVARCHAR(20)    NOT NULL    DEFAULT 'Primary',  -- Primary, Joint, Beneficiary
    IsActive                BIT             NOT NULL    DEFAULT 1,
    AddedDate               DATE            NOT NULL    DEFAULT CAST(GETDATE() AS DATE),
    RemovedDate             DATE            NULL,
    CreatedAt               DATETIME2       NOT NULL    DEFAULT SYSUTCDATETIME(),
    
    CONSTRAINT PK_CustomerAccount PRIMARY KEY CLUSTERED (CustomerAccountID ASC),
    CONSTRAINT FK_CustomerAccount_Account FOREIGN KEY (AccountID) REFERENCES Account(AccountID),
    CONSTRAINT FK_CustomerAccount_Customer FOREIGN KEY (CustomerID) REFERENCES Customer(CustomerID),
    CONSTRAINT UQ_CustomerAccount_Account_Customer UNIQUE NONCLUSTERED (AccountID ASC, CustomerID ASC),
    CONSTRAINT CHK_CustomerAccount_RelationshipType CHECK (RelationshipType IN ('Primary', 'Joint', 'Beneficiary'))
);
GO

-- Guarantees at most one active Primary owner per account (vw_AccountDetails and other
-- views join on RelationshipType = 'Primary' and assume exactly one row).
CREATE UNIQUE INDEX UQ_CustomerAccount_OnePrimaryPerAccount
ON CustomerAccount(AccountID)
WHERE RelationshipType = 'Primary' AND IsActive = 1;
GO

-- Step 6.2.1: Drop the foreign key constraint from Account table
ALTER TABLE Account
DROP CONSTRAINT FK_Account_Customer;

-- Step 6.2.2: Drop the CustomerID column from Account table
ALTER TABLE Account
DROP COLUMN CustomerID;
GO

-- Step 7.1: Insert sample data into SecurityQuestion
INSERT INTO SecurityQuestion (QuestionText)
VALUES 
    (N'What was the name of your first pet?'),
    (N'What is your mother''s maiden name?'),
    (N'What was the name of your elementary school?'),
    (N'What was your childhood nickname?'),
    (N'In what city were you born?');

    -- Step 7.2: Insert sample data into TransactionType
INSERT INTO TransactionType (TransactionTypeName, TransactionFeeAmount)
VALUES 
    (N'Deposit', NULL),          -- إيداع بدون رسوم
    (N'Withdrawal', NULL),       -- سحب بدون رسوم (قد تطبق رسوم حسب سياسة البنك)
    (N'Transfer', 5.00),         -- تحويل برسوم 5 جنيه
    (N'Interest Payment', NULL), -- دفع فائدة بدون رسوم
    (N'Fee Deduction', NULL);    -- خصم رسوم (يحدد المبلغ في العملية نفسها)

    -- Step 7.3: Insert sample data into FailedTransactionErrorType
INSERT INTO FailedTransactionErrorType (ErrorTypeName, ErrorDescription)
VALUES 
    (N'Insufficient Funds', N'Account balance is less than the requested amount.'),
    (N'Account Closed', N'The account is closed and cannot process transactions.'),
    (N'Account Frozen', N'The account is frozen due to administrative action.'),
    (N'Daily Limit Exceeded', N'Transaction exceeds the daily withdrawal limit.'),
    (N'Invalid Account', N'The target account number does not exist.'),
    (N'System Error', N'An unexpected system error occurred during processing.');

GO

-- Step 7.4: Insert sample data into AccountType
INSERT INTO AccountType (AccountTypeName, AllowsOverdraft)
VALUES 
    (N'Savings', 0),      -- حساب توفير لا يسمح بالسحب على المكشوف
    (N'Checking', 1),     -- حساب جاري يسمح بالسحب على المكشوف
    (N'Business', 1);     -- حساب تجاري يسمح بالسحب على المكشوف

GO

-- Step 7.5: Insert sample data into AccountStatus
INSERT INTO AccountStatus (StatusName, AllowsTransactions)
VALUES 
    (N'Active', 1),       -- نشط ويسمح بالعمليات
    (N'Frozen', 0),       -- مجمد ولا يسمح بأي عمليات
    (N'Closed', 0);       -- مغلق نهائياً

GO

-- Step 7.6: Insert sample data into SavingsInterestRate
INSERT INTO SavingsInterestRate (InterestRateValue, InterestRateDescription, IsActive, EffectiveDate)
VALUES 
    (2.50, N'Basic Savings - 2.5% Annual', 1, '2024-01-01'),
    (3.00, N'Premium Savings - 3.0% Annual', 1, '2024-01-01'),
    (1.75, N'Youth Savings - 1.75% Annual', 1, '2024-01-01');

GO

-- Step 7.7: Insert sample customers
OPEN SYMMETRIC KEY CustomerDataKey DECRYPTION BY CERTIFICATE CustomerDataCert;

INSERT INTO Customer (FirstName, LastName, DateOfBirth, Email, PhoneNumber, AddressLine1, City, Country, NationalIDEncrypted, NationalIDHash)
VALUES 
    (N'Ahmed', N'Hassan', '1990-05-15', 'ahmed.hassan@email.com', '+201001234567', N'123 Nile Street', N'Cairo', N'Egypt',
        ENCRYPTBYKEY(KEY_GUID('CustomerDataKey'), '29005151234567'), dbo.fn_HashNationalID('29005151234567')),
    (N'Sara', N'Ali', '1985-11-22', 'sara.ali@email.com', '+201112345678', N'45 Port Said Avenue', N'Alexandria', N'Egypt',
        ENCRYPTBYKEY(KEY_GUID('CustomerDataKey'), '28511221234568'), dbo.fn_HashNationalID('28511221234568')),
    (N'Mohamed', N'Mahmoud', '2004-12-15', 'mohamedmahmoud121519@gmail.com', '+201274066941', N'78 Suez Canal Road', N'Ismailia', N'Egypt',
        ENCRYPTBYKEY(KEY_GUID('CustomerDataKey'), '29203081234569'), dbo.fn_HashNationalID('29203081234569')),
    (N'Layla', N'Mahmoud', '1988-07-19', 'layla.mahmoud@email.com', '+201334567890', N'12 Tahrir Square', N'Giza', N'Egypt',
        ENCRYPTBYKEY(KEY_GUID('CustomerDataKey'), '28807191234570'), dbo.fn_HashNationalID('28807191234570')),
    (N'Youssef', N'Kamal', '1995-12-02', 'youssef.kamal@email.com', '+201445678901', N'56 Salam Street', N'Port Said', N'Egypt',
        ENCRYPTBYKEY(KEY_GUID('CustomerDataKey'), '29512021234571'), dbo.fn_HashNationalID('29512021234571'));


CLOSE SYMMETRIC KEY CustomerDataKey;

GO

-- Step 7.8: Insert sample employees
INSERT INTO Employee (FirstName, LastName, DateOfBirth, Email, PhoneNumber, HireDate, Position, Department, IsActive)
VALUES 
    (N'Khaled', N'El-Sayed', '1980-02-10', 'khaled.elsayed@suezcanalbank.com', '+201550011223', '2015-06-01', N'Branch Manager', N'Retail Banking', 1),
    (N'Mona', N'Fathy', '1987-09-15', 'mona.fathy@suezcanalbank.com', '+201561122334', '2018-03-15', N'Senior Teller', N'Retail Banking', 1),
    (N'Hany', N'Ragab', '1990-04-22', 'hany.ragab@suezcanalbank.com', '+201572233445', '2020-11-01', N'Loan Officer', N'Corporate Banking', 1),
    (N'Nadia', N'Hussein', '1985-12-07', 'nadia.hussein@suezcanalbank.com', '+201583344556', '2016-08-20', N'Customer Service Representative', N'Retail Banking', 1),
    (N'Tarek', N'Nabil', '1993-07-30', 'tarek.nabil@suezcanalbank.com', '+201594455667', '2022-01-10', N'IT Support Specialist', N'Information Technology', 1);

GO

-- Step 7.9.1: Create Bank Accounts
INSERT INTO Account (AccountTypeID, AccountStatusID, CurrentBalance, InterestSavingsRateID, OpenedDate)
VALUES 
    -- Ahmed Hassan (CustomerID 1000): Savings Account with 5000 EGP balance
    (1, 1, 5000.00, 1, '2024-06-01'),
    
    -- Ahmed Hassan (CustomerID 1000): Checking Account with 2500 EGP balance
    (2, 1, 2500.00, NULL, '2024-08-15'),
    
    -- Sara Ali (CustomerID 1001): Savings Account with 10000 EGP balance
    (1, 1, 10000.00, 2, '2024-01-20'),
    
    -- Mohamed Mahmoud (CustomerID 1002): Checking Account with 3500 EGP balance
    (2, 1, 3500.00, NULL, '2024-09-10'),
    
    -- Layla Mahmoud (CustomerID 1003): Savings Account with 7500 EGP balance
    (1, 1, 7500.00, 1, '2024-05-05'),
    
    -- Youssef Kamal & Sara Ali Joint Account: Savings Account with 15000 EGP balance
    (1, 1, 15000.00, 3, '2024-03-12');

GO

-- Step 7.9.2: Link Accounts to Customers via CustomerAccount
INSERT INTO CustomerAccount (AccountID, CustomerID, RelationshipType)
VALUES 
    -- Account 100000 (Ahmed Savings) -> Ahmed Hassan as Primary
    (100000, 1000, 'Primary'),
    
    -- Account 100001 (Ahmed Checking) -> Ahmed Hassan as Primary
    (100001, 1000, 'Primary'),
    
    -- Account 100002 (Sara Savings) -> Sara Ali as Primary
    (100002, 1001, 'Primary'),
    
    -- Account 100003 (Mohamed Checking) -> Mohamed Ibrahim as Primary
    (100003, 1002, 'Primary'),
    
    -- Account 100004 (Layla Savings) -> Layla Mahmoud as Primary
    (100004, 1003, 'Primary'),
    
    -- Account 100005 (Joint Savings) -> Youssef Kamal as Primary
    (100005, 1004, 'Primary'),
    
    -- Account 100005 (Joint Savings) -> Sara Ali as Joint
    (100005, 1001, 'Joint');

GO

-- Step 7.10: Insert sample UserLogin records
-- Password hashes below are real bcrypt hashes (cost 12) generated by
-- app-web/scripts/generate-password-hashes.mjs for the demo passwords listed
-- in that script (e.g. ahmed.hassan / ahmed123). Demo credentials only.
INSERT INTO UserLogin (Username, PasswordHash, LoginType, CustomerID, EmployeeID, IsActive)
VALUES 
    -- Customer Logins
    ('ahmed.hassan', '$2a$12$nTPn1YuhXVxJHI3oC7McIupSbY9KToqWC0BhqsWWhDmPPrwz9pqLK', 'C', 1000, NULL, 1),
    ('sara.ali', '$2a$12$qJ3rZbENl23XxLpEMkhmfOKDVWCtVvh.Y96EKMUQvz1tAjcSpsH76', 'C', 1001, NULL, 1),
    ('mohamed.mahmoud', '$2a$12$pjielaieAZDrZWodbyCC1OANOAM3U/efLoMQJg9ggNMdZGDBpAbSy', 'C', 1002, NULL, 1),
    ('layla.mahmoud', '$2a$12$soAhyXbT0XZomajSgEo4pem.FnpdNMwpGcQoe/ODQmqfdheGe5AN6', 'C', 1003, NULL, 1),
    ('youssef.kamal', '$2a$12$CmHxGTCez..iL8WsLZ5q7.w6J5Bo8qHKdLRLZ7LWMjeuVF9JtHo8K', 'C', 1004, NULL, 1),
    
    -- Employee Logins
    ('khaled.elsayed', '$2a$12$kb6L953Ko9H7OBozwNiPOOybd9S/GtZUW/xZM77TyIFWOS8cauys.', 'E', NULL, 2000, 1),
    ('mona.fathy', '$2a$12$PfSFzvH/leTez4zyNlUXee1ZBbTVENkLyFOn5JJ90DT5iaY5QSiEy', 'E', NULL, 2001, 1),
    ('hany.ragab', '$2a$12$zwAxD0yky3qJ/mJ9p2YqDOE3XBfem/58u2lXh0jG0Sa23uirMaWE.', 'E', NULL, 2002, 1);

GO

-- Step 7.11: Insert sample security answers
INSERT INTO UserSecurityAnswer (UserLoginID, SecurityQuestionID, AnswerHash)
VALUES 
    -- Ahmed Hassan (UserLoginID 1) -> Question 1
    (1, 1, 'TEMP_HASH_fluffy'),
    -- Sara Ali (UserLoginID 2) -> Question 2
    (2, 2, 'TEMP_HASH_maiden_name'),
    -- Mohamed Mahmoud (UserLoginID 3) -> Question 3
    (3, 3, 'TEMP_HASH_school_name'),
    -- Layla Mahmoud (UserLoginID 4) -> Question 4
    (4, 4, 'TEMP_HASH_nickname'),
    -- Youssef Kamal (UserLoginID 5) -> Question 5
    (5, 5, 'TEMP_HASH_city_born'),
    
    -- Khaled El-Sayed (UserLoginID 6) -> Question 1
    (6, 1, 'TEMP_HASH_employee_pet'),
    -- Mona Fathy (UserLoginID 7) -> Question 2
    (7, 2, 'TEMP_HASH_employee_maiden'),
    -- Hany Ragab (UserLoginID 8) -> Question 3
    (8, 3, 'TEMP_HASH_employee_school');

-- Step 8: Sample transactions are created further below (Step 9.4), once the
-- transaction stored procedures exist — so the seed data exercises the same
-- validation, locking and fee logic real transactions will use, instead of
-- writing balances and Transaction rows by hand.

-- Step 9.1: Stored Procedure for transferring funds between two accounts
GO

CREATE PROCEDURE usp_TransferFunds
    @FromAccountID      INT,
    @ToAccountID        INT,
    @Amount             DECIMAL(18,2),
    @Description        NVARCHAR(255) = NULL,
    @InitiatingCustomerID INT = NULL,
    @AuthorizingEmployeeID INT = NULL,
    @UserLoginID        INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- Automatically rollback on error

    BEGIN TRY
        DECLARE @FromBalance DECIMAL(18,2);
        DECLARE @ToBalance DECIMAL(18,2);
        DECLARE @FromAccountStatusID INT;
        DECLARE @ToAccountStatusID INT;
        DECLARE @FromAllowsOverdraft BIT;
        DECLARE @FromBalanceAfterTransfer DECIMAL(18,2);
        DECLARE @FromNewBalance DECIMAL(18,2);
        DECLARE @ToNewBalance DECIMAL(18,2);
        DECLARE @TransferFee DECIMAL(10,2);
        DECLARE @TransferTypeID INT = (SELECT TransactionTypeID FROM TransactionType WHERE TransactionTypeName = 'Transfer');
        DECLARE @FeeTypeID INT = (SELECT TransactionTypeID FROM TransactionType WHERE TransactionTypeName = 'Fee Deduction');

        IF @TransferTypeID IS NULL OR @FeeTypeID IS NULL
            THROW 50000, 'Required TransactionType lookup rows are missing.', 1;

        SET @TransferFee = ISNULL((SELECT TransactionFeeAmount FROM TransactionType WHERE TransactionTypeID = @TransferTypeID), 0);

        -- Validate amount
        IF @Amount <= 0
            THROW 50001, 'Transfer amount must be positive.', 1;

        -- Check if source and destination are different accounts
        IF @FromAccountID = @ToAccountID
            THROW 50002, 'Source and destination accounts cannot be the same.', 1;

        -- Every transaction must be attributable to someone — otherwise it's an
        -- untraceable movement of money with no audit trail.
        IF @InitiatingCustomerID IS NULL AND @AuthorizingEmployeeID IS NULL
            THROW 50011, 'A transfer must be attributed to an initiating customer or an authorizing employee.', 1;

        IF @AuthorizingEmployeeID IS NOT NULL
        BEGIN
            -- An employee override only counts if that employee genuinely exists,
            -- is active, and holds a role allowed to process transactions.
            -- NOTE: Position is free text, so this LIKE check is a stop-gap, not a
            -- real RBAC system — a proper fix adds an EmployeeRole/Permission table.
            IF NOT EXISTS (
                SELECT 1 FROM Employee
                WHERE EmployeeID = @AuthorizingEmployeeID
                  AND IsActive = 1
                  AND (Position LIKE '%Teller%' OR Position LIKE '%Manager%')
            )
                THROW 50009, 'Authorizing employee does not exist, is inactive, or is not authorized to process transactions.', 1;
        END
        ELSE
        BEGIN
            -- No employee override: the initiating customer must own the source account.
            IF NOT EXISTS (
                SELECT 1 FROM CustomerAccount
                WHERE AccountID = @FromAccountID
                  AND CustomerID = @InitiatingCustomerID
                  AND IsActive = 1
            )
                THROW 50008, 'Initiating customer does not own the source account.', 1;
        END

        BEGIN TRANSACTION;

        -- Lock both accounts in a fixed order (ascending AccountID) regardless of
        -- transfer direction, so two concurrent opposite-direction transfers can't
        -- deadlock, and UPDLOCK/HOLDLOCK stop a second transaction from reading a
        -- stale balance while this one is in flight.
        IF @FromAccountID < @ToAccountID
        BEGIN
            SELECT @FromBalance = a.CurrentBalance, @FromAccountStatusID = a.AccountStatusID, @FromAllowsOverdraft = at.AllowsOverdraft
            FROM Account a WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN AccountType at ON a.AccountTypeID = at.AccountTypeID
            WHERE a.AccountID = @FromAccountID;

            IF @@ROWCOUNT = 0
                THROW 50003, 'Source account does not exist.', 1;

            SELECT @ToBalance = a.CurrentBalance, @ToAccountStatusID = a.AccountStatusID
            FROM Account a WITH (UPDLOCK, HOLDLOCK)
            WHERE a.AccountID = @ToAccountID;

            IF @@ROWCOUNT = 0
                THROW 50006, 'Destination account does not exist.', 1;
        END
        ELSE
        BEGIN
            SELECT @ToBalance = a.CurrentBalance, @ToAccountStatusID = a.AccountStatusID
            FROM Account a WITH (UPDLOCK, HOLDLOCK)
            WHERE a.AccountID = @ToAccountID;

            IF @@ROWCOUNT = 0
                THROW 50006, 'Destination account does not exist.', 1;

            SELECT @FromBalance = a.CurrentBalance, @FromAccountStatusID = a.AccountStatusID, @FromAllowsOverdraft = at.AllowsOverdraft
            FROM Account a WITH (UPDLOCK, HOLDLOCK)
            INNER JOIN AccountType at ON a.AccountTypeID = at.AccountTypeID
            WHERE a.AccountID = @FromAccountID;

            IF @@ROWCOUNT = 0
                THROW 50003, 'Source account does not exist.', 1;
        END

        -- Check if source account allows transactions
        IF NOT EXISTS (SELECT 1 FROM AccountStatus WHERE AccountStatusID = @FromAccountStatusID AND AllowsTransactions = 1)
            THROW 50004, 'Source account is not active for transactions.', 1;

        -- Check if destination account allows transactions (e.g., not closed)
        IF NOT EXISTS (SELECT 1 FROM AccountStatus WHERE AccountStatusID = @ToAccountStatusID AND AllowsTransactions = 1)
            THROW 50007, 'Destination account is not active for receiving transfers.', 1;

        -- Check sufficient funds for amount + fee (or overdraft allowed)
        IF (@FromBalance < @Amount + @TransferFee) AND @FromAllowsOverdraft = 0
            THROW 50005, 'Insufficient funds in source account.', 1;

        -- Calculate new balances
        SET @FromBalanceAfterTransfer = @FromBalance - @Amount;
        SET @FromNewBalance = @FromBalanceAfterTransfer - @TransferFee;
        SET @ToNewBalance = @ToBalance + @Amount;

        -- Update source account (transfer amount + fee)
        UPDATE Account
        SET CurrentBalance = @FromNewBalance,
            UpdatedAt = SYSUTCDATETIME()
        WHERE AccountID = @FromAccountID;

        -- Update destination account
        UPDATE Account
        SET CurrentBalance = @ToNewBalance,
            UpdatedAt = SYSUTCDATETIME()
        WHERE AccountID = @ToAccountID;

        -- Log debit transaction (from account)
        INSERT INTO [Transaction] (
            AccountID, TransactionTypeID, Amount, PreviousBalance, NewBalance,
            Description, CustomerID, EmployeeID, UserLoginID
        )
        VALUES (
            @FromAccountID, @TransferTypeID, -@Amount, @FromBalance, @FromBalanceAfterTransfer,
            ISNULL(@Description, 'Transfer to account ' + CAST(@ToAccountID AS NVARCHAR)),
            @InitiatingCustomerID, @AuthorizingEmployeeID, @UserLoginID
        );

        -- Log fee deduction, if any
        IF @TransferFee > 0
        BEGIN
            INSERT INTO [Transaction] (
                AccountID, TransactionTypeID, Amount, PreviousBalance, NewBalance,
                Description, CustomerID, EmployeeID, UserLoginID
            )
            VALUES (
                @FromAccountID, @FeeTypeID, -@TransferFee, @FromBalanceAfterTransfer, @FromNewBalance,
                'Transfer fee', @InitiatingCustomerID, @AuthorizingEmployeeID, @UserLoginID
            );
        END

        -- Log credit transaction (to account)
        INSERT INTO [Transaction] (
            AccountID, TransactionTypeID, Amount, PreviousBalance, NewBalance,
            Description, CustomerID, EmployeeID, UserLoginID
        )
        VALUES (
            @ToAccountID, @TransferTypeID, @Amount, @ToBalance, @ToNewBalance,
            ISNULL(@Description, 'Transfer from account ' + CAST(@FromAccountID AS NVARCHAR)),
            @InitiatingCustomerID, @AuthorizingEmployeeID, @UserLoginID
        );

        COMMIT TRANSACTION;

        -- Return success information
        SELECT 
            'Transfer successful' AS Status,
            @FromAccountID AS FromAccount,
            @ToAccountID AS ToAccount,
            @Amount AS Amount,
            @TransferFee AS FeeCharged,
            @FromNewBalance AS FromNewBalance,
            @ToNewBalance AS ToNewBalance;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        DECLARE @ErrInsufficientFunds INT = (SELECT FailedTransactionErrorTypeID FROM FailedTransactionErrorType WHERE ErrorTypeName = 'Insufficient Funds');
        DECLARE @ErrInvalidAccount INT = (SELECT FailedTransactionErrorTypeID FROM FailedTransactionErrorType WHERE ErrorTypeName = 'Invalid Account');
        DECLARE @ErrAccountFrozen INT = (SELECT FailedTransactionErrorTypeID FROM FailedTransactionErrorType WHERE ErrorTypeName = 'Account Frozen');
        DECLARE @ErrSystem INT = (SELECT FailedTransactionErrorTypeID FROM FailedTransactionErrorType WHERE ErrorTypeName = 'System Error');
        DECLARE @SafeTransferTypeID INT = (SELECT TransactionTypeID FROM TransactionType WHERE TransactionTypeName = 'Transfer');
        DECLARE @ValidFromAccountID INT = (SELECT AccountID FROM Account WHERE AccountID = @FromAccountID);
        DECLARE @ValidDestinationAccountID INT = (SELECT AccountID FROM Account WHERE AccountID = @ToAccountID);

        -- If the source account itself doesn't exist, there's nothing valid to
        -- attach this failure to (AccountID is NOT NULL + FK'd) — surface the
        -- original error without a secondary logging failure.
        IF @ValidFromAccountID IS NULL
        BEGIN
            THROW;
        END

        -- Log failed transfer attempt
        INSERT INTO FailedTransactionLog (
            AccountID, DestinationAccountID, TransactionTypeID, FailedTransactionErrorTypeID,
            Amount, CurrentBalanceAtAttempt, Description,
            CustomerID, EmployeeID, UserLoginID, ErrorDetailsXML
        )
        SELECT 
            @ValidFromAccountID, 
            @ValidDestinationAccountID,
            @SafeTransferTypeID,
            CASE 
                WHEN ERROR_NUMBER() = 50005 THEN @ErrInsufficientFunds
                WHEN ERROR_NUMBER() IN (50003, 50006, 50008, 50009, 50011) THEN @ErrInvalidAccount
                WHEN ERROR_NUMBER() IN (50004, 50007) THEN @ErrAccountFrozen
                ELSE @ErrSystem
            END,
            @Amount,
            ISNULL(@FromBalance, 0),
            @Description,
            @InitiatingCustomerID,
            @AuthorizingEmployeeID,
            @UserLoginID,
            (SELECT 
                ERROR_NUMBER() AS ErrorNumber,
                ERROR_MESSAGE() AS ErrorMessage,
                ERROR_LINE() AS ErrorLine
             FOR XML PATH('Error'), ROOT('Errors'));

        -- Re-throw the error
        THROW;
    END CATCH
END;

-- Step 9.2: Stored Procedure for depositing funds into an account
GO

CREATE PROCEDURE usp_DepositFunds
    @AccountID              INT,
    @Amount                 DECIMAL(18,2),
    @Description            NVARCHAR(255) = NULL,
    @InitiatingCustomerID   INT = NULL,
    @AuthorizingEmployeeID  INT = NULL,
    @UserLoginID            INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        DECLARE @CurrentBalance DECIMAL(18,2);
        DECLARE @AccountStatusID INT;
        DECLARE @NewBalance DECIMAL(18,2);
        DECLARE @DepositTypeID INT = (SELECT TransactionTypeID FROM TransactionType WHERE TransactionTypeName = 'Deposit');

        IF @DepositTypeID IS NULL
            THROW 50000, 'Required TransactionType lookup row is missing.', 1;

        -- Validate amount
        IF @Amount <= 0
            THROW 50101, 'Deposit amount must be positive.', 1;

        -- Every transaction must be attributable to someone.
        IF @InitiatingCustomerID IS NULL AND @AuthorizingEmployeeID IS NULL
            THROW 50104, 'A deposit must be attributed to an initiating customer or an authorizing employee.', 1;

        IF @AuthorizingEmployeeID IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM Employee WHERE EmployeeID = @AuthorizingEmployeeID AND IsActive = 1
        )
            THROW 50105, 'Authorizing employee does not exist or is inactive.', 1;

        BEGIN TRANSACTION;

        -- UPDLOCK stops a concurrent deposit/withdrawal on the same account from
        -- reading this balance before this transaction commits its update.
        SELECT 
            @CurrentBalance = a.CurrentBalance,
            @AccountStatusID = a.AccountStatusID
        FROM Account a WITH (UPDLOCK, HOLDLOCK)
        WHERE a.AccountID = @AccountID;

        IF @@ROWCOUNT = 0
            THROW 50102, 'Account does not exist.', 1;

        -- Check if account allows transactions
        IF NOT EXISTS (SELECT 1 FROM AccountStatus WHERE AccountStatusID = @AccountStatusID AND AllowsTransactions = 1)
            THROW 50103, 'Account is not active for deposits.', 1;

        SET @NewBalance = @CurrentBalance + @Amount;

        -- Update account balance
        UPDATE Account
        SET CurrentBalance = @NewBalance,
            UpdatedAt = SYSUTCDATETIME()
        WHERE AccountID = @AccountID;

        -- Log transaction
        INSERT INTO [Transaction] (
            AccountID, TransactionTypeID, Amount, PreviousBalance, NewBalance,
            Description, CustomerID, EmployeeID, UserLoginID
        )
        VALUES (
            @AccountID, @DepositTypeID, @Amount, @CurrentBalance, @NewBalance,
            ISNULL(@Description, 'Deposit'),
            @InitiatingCustomerID, @AuthorizingEmployeeID, @UserLoginID
        );

        COMMIT TRANSACTION;

        SELECT 'Deposit successful' AS Status, @AccountID AS AccountID, @Amount AS Amount, @NewBalance AS NewBalance;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        DECLARE @SafeDepositTypeID INT = (SELECT TransactionTypeID FROM TransactionType WHERE TransactionTypeName = 'Deposit');
        DECLARE @ErrSystemDeposit INT = (SELECT FailedTransactionErrorTypeID FROM FailedTransactionErrorType WHERE ErrorTypeName = 'System Error');
        DECLARE @ValidDepositAccountID INT = (SELECT AccountID FROM Account WHERE AccountID = @AccountID);

        IF @ValidDepositAccountID IS NULL
        BEGIN
            THROW;
        END

        -- Log failed deposit
        INSERT INTO FailedTransactionLog (
            AccountID, TransactionTypeID, FailedTransactionErrorTypeID,
            Amount, CurrentBalanceAtAttempt, Description,
            CustomerID, EmployeeID, UserLoginID, ErrorDetailsXML
        )
        SELECT 
            @ValidDepositAccountID, @SafeDepositTypeID, @ErrSystemDeposit,
            @Amount, ISNULL(@CurrentBalance, 0), @Description,
            @InitiatingCustomerID, @AuthorizingEmployeeID, @UserLoginID,
            (SELECT ERROR_NUMBER() AS ErrorNumber, ERROR_MESSAGE() AS ErrorMessage FOR XML PATH('Error'));

        THROW;
    END CATCH
END;

-- Step 9.3: Stored Procedure for withdrawing funds from an account
GO

CREATE PROCEDURE usp_WithdrawFunds
    @AccountID              INT,
    @Amount                 DECIMAL(18,2),
    @Description            NVARCHAR(255) = NULL,
    @InitiatingCustomerID   INT = NULL,
    @AuthorizingEmployeeID  INT = NULL,
    @UserLoginID            INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        DECLARE @CurrentBalance DECIMAL(18,2);
        DECLARE @AccountStatusID INT;
        DECLARE @AllowsOverdraft BIT;
        DECLARE @NewBalance DECIMAL(18,2);
        DECLARE @WithdrawalTypeID INT = (SELECT TransactionTypeID FROM TransactionType WHERE TransactionTypeName = 'Withdrawal');

        IF @WithdrawalTypeID IS NULL
            THROW 50000, 'Required TransactionType lookup row is missing.', 1;

        -- Validate amount
        IF @Amount <= 0
            THROW 50201, 'Withdrawal amount must be positive.', 1;

        -- Every transaction must be attributable to someone.
        IF @InitiatingCustomerID IS NULL AND @AuthorizingEmployeeID IS NULL
            THROW 50206, 'A withdrawal must be attributed to an initiating customer or an authorizing employee.', 1;

        IF @AuthorizingEmployeeID IS NOT NULL
        BEGIN
            -- NOTE: Position is free text, so this LIKE check is a stop-gap, not a
            -- real RBAC system — a proper fix adds an EmployeeRole/Permission table.
            IF NOT EXISTS (
                SELECT 1 FROM Employee
                WHERE EmployeeID = @AuthorizingEmployeeID
                  AND IsActive = 1
                  AND (Position LIKE '%Teller%' OR Position LIKE '%Manager%')
            )
                THROW 50207, 'Authorizing employee does not exist, is inactive, or is not authorized to process transactions.', 1;
        END
        ELSE
        BEGIN
            -- No employee override: the initiating customer must own this account.
            IF NOT EXISTS (
                SELECT 1 FROM CustomerAccount
                WHERE AccountID = @AccountID
                  AND CustomerID = @InitiatingCustomerID
                  AND IsActive = 1
            )
                THROW 50205, 'Initiating customer does not own this account.', 1;
        END

        BEGIN TRANSACTION;

        -- UPDLOCK stops a concurrent deposit/withdrawal/transfer on the same
        -- account from reading this balance before this transaction commits.
        SELECT 
            @CurrentBalance = a.CurrentBalance,
            @AccountStatusID = a.AccountStatusID,
            @AllowsOverdraft = at.AllowsOverdraft
        FROM Account a WITH (UPDLOCK, HOLDLOCK)
        INNER JOIN AccountType at ON a.AccountTypeID = at.AccountTypeID
        WHERE a.AccountID = @AccountID;

        IF @@ROWCOUNT = 0
            THROW 50202, 'Account does not exist.', 1;

        -- Check if account allows transactions
        IF NOT EXISTS (SELECT 1 FROM AccountStatus WHERE AccountStatusID = @AccountStatusID AND AllowsTransactions = 1)
            THROW 50203, 'Account is not active for withdrawals.', 1;

        -- Check sufficient funds
        IF @CurrentBalance < @Amount AND @AllowsOverdraft = 0
            THROW 50204, 'Insufficient funds.', 1;

        SET @NewBalance = @CurrentBalance - @Amount;

        -- Update account balance
        UPDATE Account
        SET CurrentBalance = @NewBalance,
            UpdatedAt = SYSUTCDATETIME()
        WHERE AccountID = @AccountID;

        -- Log transaction
        INSERT INTO [Transaction] (
            AccountID, TransactionTypeID, Amount, PreviousBalance, NewBalance,
            Description, CustomerID, EmployeeID, UserLoginID
        )
        VALUES (
            @AccountID, @WithdrawalTypeID, -@Amount, @CurrentBalance, @NewBalance,
            ISNULL(@Description, 'Withdrawal'),
            @InitiatingCustomerID, @AuthorizingEmployeeID, @UserLoginID
        );

        -- Log overdraft if balance became negative
        IF @NewBalance < 0
        BEGIN
            INSERT INTO OverdraftLog (AccountID, TransactionID, OverdraftAmount, BalanceAfterOverdraft)
            SELECT @AccountID, SCOPE_IDENTITY(), ABS(@NewBalance), @NewBalance;
        END

        COMMIT TRANSACTION;

        SELECT 'Withdrawal successful' AS Status, @AccountID AS AccountID, @Amount AS Amount, @NewBalance AS NewBalance;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        DECLARE @SafeWithdrawalTypeID INT = (SELECT TransactionTypeID FROM TransactionType WHERE TransactionTypeName = 'Withdrawal');
        DECLARE @ErrInsufficientFundsW INT = (SELECT FailedTransactionErrorTypeID FROM FailedTransactionErrorType WHERE ErrorTypeName = 'Insufficient Funds');
        DECLARE @ErrInvalidAccountW INT = (SELECT FailedTransactionErrorTypeID FROM FailedTransactionErrorType WHERE ErrorTypeName = 'Invalid Account');
        DECLARE @ErrSystemW INT = (SELECT FailedTransactionErrorTypeID FROM FailedTransactionErrorType WHERE ErrorTypeName = 'System Error');
        DECLARE @ValidWithdrawAccountID INT = (SELECT AccountID FROM Account WHERE AccountID = @AccountID);

        IF @ValidWithdrawAccountID IS NULL
        BEGIN
            THROW;
        END

        -- Log failed withdrawal
        INSERT INTO FailedTransactionLog (
            AccountID, TransactionTypeID, FailedTransactionErrorTypeID,
            Amount, CurrentBalanceAtAttempt, Description,
            CustomerID, EmployeeID, UserLoginID, ErrorDetailsXML
        )
        SELECT 
            @ValidWithdrawAccountID, @SafeWithdrawalTypeID,
            CASE 
                WHEN ERROR_NUMBER() = 50204 THEN @ErrInsufficientFundsW
                WHEN ERROR_NUMBER() IN (50202, 50205, 50207) THEN @ErrInvalidAccountW
                ELSE @ErrSystemW
            END,
            @Amount, ISNULL(@CurrentBalance, 0), @Description,
            @InitiatingCustomerID, @AuthorizingEmployeeID, @UserLoginID,
            (SELECT ERROR_NUMBER() AS ErrorNumber, ERROR_MESSAGE() AS ErrorMessage FOR XML PATH('Error'));

        THROW;
    END CATCH
END;
GO

-- Step 9.3.1: Admin account creation. Opens a new, zero-balance account and
-- links it to its primary customer in one transaction. Any opening deposit is
-- a separate usp_DepositFunds call afterward, so it goes through the normal
-- transaction/audit trail instead of being silently set via a column default.
CREATE PROCEDURE usp_AdminOpenAccount
    @CustomerID             INT,
    @AccountTypeID          INT,
    @InterestSavingsRateID  INT = NULL,
    @AuthorizingEmployeeID  INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM Customer WHERE CustomerID = @CustomerID AND IsActive = 1)
        THROW 50301, 'Customer does not exist or is inactive.', 1;

    IF NOT EXISTS (
        SELECT 1 FROM Employee
        WHERE EmployeeID = @AuthorizingEmployeeID
          AND IsActive = 1
          AND (Position LIKE '%Manager%' OR Position LIKE '%Admin%')
    )
        THROW 50302, 'Authorizing employee does not exist, is inactive, or is not authorized to open accounts.', 1;

    DECLARE @ActiveStatusID INT = (SELECT AccountStatusID FROM AccountStatus WHERE StatusName = 'Active');
    DECLARE @NewAccountID INT;

    BEGIN TRANSACTION;

    INSERT INTO Account (AccountTypeID, AccountStatusID, InterestSavingsRateID)
    VALUES (@AccountTypeID, @ActiveStatusID, @InterestSavingsRateID);

    SET @NewAccountID = SCOPE_IDENTITY();

    INSERT INTO CustomerAccount (AccountID, CustomerID, RelationshipType, IsActive)
    VALUES (@NewAccountID, @CustomerID, 'Primary', 1);

    COMMIT TRANSACTION;

    SELECT @NewAccountID AS AccountID;
END;
GO

-- Step 9.4: Sample transactions, now executed through the procedures above so
-- they get the same validation, locking and fee handling as real traffic.
-- Each call is individually try/caught: seed-data mistakes shouldn't prevent the
-- rest of the script (triggers, views, roles, permissions) from being created.

-- Deposits
BEGIN TRY EXEC usp_DepositFunds @AccountID = 100000, @Amount = 2000.00, @Description = 'Cash deposit at branch', @InitiatingCustomerID = 1000; END TRY
BEGIN CATCH PRINT 'Seed deposit (100000) failed: ' + ERROR_MESSAGE(); END CATCH

BEGIN TRY EXEC usp_DepositFunds @AccountID = 100002, @Amount = 5000.00, @Description = 'Salary transfer', @InitiatingCustomerID = 1001; END TRY
BEGIN CATCH PRINT 'Seed deposit (100002) failed: ' + ERROR_MESSAGE(); END CATCH

BEGIN TRY EXEC usp_DepositFunds @AccountID = 100005, @Amount = 3000.00, @Description = 'Joint savings deposit', @InitiatingCustomerID = 1004; END TRY
BEGIN CATCH PRINT 'Seed deposit (100005) failed: ' + ERROR_MESSAGE(); END CATCH

-- Withdrawals (self-service, so ownership is checked against CustomerAccount)
BEGIN TRY EXEC usp_WithdrawFunds @AccountID = 100001, @Amount = 1500.00, @Description = 'ATM withdrawal', @InitiatingCustomerID = 1000; END TRY
BEGIN CATCH PRINT 'Seed withdrawal (100001) failed: ' + ERROR_MESSAGE(); END CATCH

BEGIN TRY EXEC usp_WithdrawFunds @AccountID = 100003, @Amount = 2000.00, @Description = 'Online bill payment', @InitiatingCustomerID = 1002; END TRY
BEGIN CATCH PRINT 'Seed withdrawal (100003) failed: ' + ERROR_MESSAGE(); END CATCH

BEGIN TRY EXEC usp_WithdrawFunds @AccountID = 100005, @Amount = 500.00, @Description = 'ATM withdrawal - joint account', @InitiatingCustomerID = 1001; END TRY
BEGIN CATCH PRINT 'Seed withdrawal (100005) failed: ' + ERROR_MESSAGE(); END CATCH

-- Transfer (2500 EGP + the 5 EGP transfer fee are both debited from the source)
BEGIN TRY EXEC usp_TransferFunds @FromAccountID = 100000, @ToAccountID = 100004, @Amount = 2500.00, @Description = 'Transfer to Layla Mahmoud', @InitiatingCustomerID = 1000; END TRY
BEGIN CATCH PRINT 'Seed transfer (100000->100004) failed: ' + ERROR_MESSAGE(); END CATCH
GO

-- Step 10.1: Trigger to auto-update UpdatedAt column on Account table
CREATE TRIGGER trg_Account_UpdateTimestamp
ON Account
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    
    UPDATE Account
    SET UpdatedAt = SYSUTCDATETIME()
    FROM Account a
    INNER JOIN inserted i ON a.AccountID = i.AccountID;
END;

-- Step 10.2: Trigger to auto-update UpdatedAt column on Customer table
GO

CREATE TRIGGER trg_Customer_UpdateTimestamp
ON Customer
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    
    UPDATE Customer
    SET UpdatedAt = SYSUTCDATETIME()
    FROM Customer c
    INNER JOIN inserted i ON c.CustomerID = i.CustomerID;
END;

-- Step 10.3: Trigger to auto-update UpdatedAt column on Employee table
GO

CREATE TRIGGER trg_Employee_UpdateTimestamp
ON Employee
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    
    UPDATE Employee
    SET UpdatedAt = SYSUTCDATETIME()
    FROM Employee e
    INNER JOIN inserted i ON e.EmployeeID = i.EmployeeID;
END;

-- Step 10.4: Trigger to auto-update UpdatedAt column on UserLogin table
GO

CREATE TRIGGER trg_UserLogin_UpdateTimestamp
ON UserLogin
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    
    UPDATE UserLogin
    SET UpdatedAt = SYSUTCDATETIME()
    FROM UserLogin u
    INNER JOIN inserted i ON u.UserLoginID = i.UserLoginID;
END;

-- Step 11.1: View for Account Details with Customer and Type Information
GO

CREATE VIEW vw_AccountDetails
AS
SELECT 
    a.AccountID,
    a.CurrentBalance,
    a.OpenedDate,
    a.ClosedDate,
    at.AccountTypeName,
    ast.StatusName AS AccountStatus,
    sir.InterestRateValue,
    sir.InterestRateDescription,
    c.CustomerID,
    c.FirstName + ' ' + c.LastName AS PrimaryCustomerName,
    c.Email AS CustomerEmail,
    c.PhoneNumber AS CustomerPhone
FROM Account a
INNER JOIN AccountType at ON a.AccountTypeID = at.AccountTypeID
INNER JOIN AccountStatus ast ON a.AccountStatusID = ast.AccountStatusID
LEFT JOIN SavingsInterestRate sir ON a.InterestSavingsRateID = sir.InterestSavingsRateID
INNER JOIN CustomerAccount ca ON a.AccountID = ca.AccountID AND ca.RelationshipType = 'Primary' AND ca.IsActive = 1
INNER JOIN Customer c ON ca.CustomerID = c.CustomerID;

-- Step 11.2: View for Customer Account Summary
GO

CREATE VIEW vw_CustomerAccountSummary
AS
SELECT 
    c.CustomerID,
    c.FirstName + ' ' + c.LastName AS CustomerName,
    COUNT(DISTINCT a.AccountID) AS TotalAccounts,
    SUM(a.CurrentBalance) AS TotalBalance,
    STRING_AGG(CAST(a.AccountID AS NVARCHAR) + ' (' + at.AccountTypeName + ')', ', ') AS AccountList
FROM Customer c
LEFT JOIN CustomerAccount ca ON c.CustomerID = ca.CustomerID AND ca.IsActive = 1
LEFT JOIN Account a ON ca.AccountID = a.AccountID
LEFT JOIN AccountType at ON a.AccountTypeID = at.AccountTypeID
GROUP BY c.CustomerID, c.FirstName, c.LastName;

-- Step 11.3: View for Transaction History with User-Friendly Details
GO

CREATE VIEW vw_TransactionHistory
AS
SELECT 
    t.TransactionID,
    t.AccountID,
    a.AccountTypeID,
    tt.TransactionTypeName,
    t.TransactionDate,
    t.Amount,
    t.PreviousBalance,
    t.NewBalance,
    t.Description,
    t.ReferenceNumber,
    c.CustomerID,
    c.FirstName + ' ' + c.LastName AS CustomerName,
    e.EmployeeID,
    e.FirstName + ' ' + e.LastName AS EmployeeName,
    ul.Username AS UserLoginName,
    t.IsSuccessful
FROM [Transaction] t
INNER JOIN Account a ON t.AccountID = a.AccountID
INNER JOIN TransactionType tt ON t.TransactionTypeID = tt.TransactionTypeID
LEFT JOIN Customer c ON t.CustomerID = c.CustomerID
LEFT JOIN Employee e ON t.EmployeeID = e.EmployeeID
LEFT JOIN UserLogin ul ON t.UserLoginID = ul.UserLoginID;

-- Step 11.4: View for Overdraft Reporting
GO

CREATE VIEW vw_OverdraftReport
AS
SELECT 
    ol.OverdraftLogID,
    ol.AccountID,
    c.FirstName + ' ' + c.LastName AS CustomerName,
    a.CurrentBalance AS CurrentAccountBalance,
    ol.OverdraftDate,
    ol.OverdraftAmount,
    ol.BalanceAfterOverdraft,
    ol.ClearedDate,
    DATEDIFF(DAY, ol.OverdraftDate, ISNULL(ol.ClearedDate, SYSUTCDATETIME())) AS DaysInOverdraft,
    ol.InterestApplied,
    t.TransactionID AS TriggeringTransactionID,
    tt.TransactionTypeName AS TriggeringTransactionType
FROM OverdraftLog ol
INNER JOIN Account a ON ol.AccountID = a.AccountID
INNER JOIN CustomerAccount ca ON a.AccountID = ca.AccountID AND ca.RelationshipType = 'Primary' AND ca.IsActive = 1
INNER JOIN Customer c ON ca.CustomerID = c.CustomerID
INNER JOIN [Transaction] t ON ol.TransactionID = t.TransactionID
INNER JOIN TransactionType tt ON t.TransactionTypeID = tt.TransactionTypeID;
GO

-- Drop if exists to avoid conflicts
IF EXISTS (SELECT 1 FROM sys.views WHERE name = 'vw_FailedTransactionReport')
    DROP VIEW vw_FailedTransactionReport;
GO

-- Create vw_FailedTransactionReport
CREATE VIEW vw_FailedTransactionReport
AS
SELECT 
    ftl.FailedTransactionID,
    ftl.AttemptedAt,
    ftl.AccountID,
    c.FirstName + ' ' + c.LastName AS CustomerName,
    tt.TransactionTypeName,
    ftl.Amount,
    ftl.CurrentBalanceAtAttempt,
    fte.ErrorTypeName,
    fte.ErrorDescription,
    ftl.Description AS TransactionDescription,
    e.FirstName + ' ' + e.LastName AS EmployeeName,
    ul.Username AS UserLoginName,
    ftl.Resolved
FROM FailedTransactionLog ftl
INNER JOIN Account a ON ftl.AccountID = a.AccountID
INNER JOIN CustomerAccount ca ON a.AccountID = ca.AccountID AND ca.RelationshipType = 'Primary'
INNER JOIN Customer c ON ca.CustomerID = c.CustomerID
INNER JOIN TransactionType tt ON ftl.TransactionTypeID = tt.TransactionTypeID
INNER JOIN FailedTransactionErrorType fte ON ftl.FailedTransactionErrorTypeID = fte.FailedTransactionErrorTypeID
LEFT JOIN Employee e ON ftl.EmployeeID = e.EmployeeID
LEFT JOIN UserLogin ul ON ftl.UserLoginID = ul.UserLoginID;
GO

-- Step 12.1: Indexes on Account table
CREATE INDEX IX_Account_AccountTypeID ON Account(AccountTypeID);
CREATE INDEX IX_Account_AccountStatusID ON Account(AccountStatusID);
CREATE INDEX IX_Account_InterestSavingsRateID ON Account(InterestSavingsRateID) WHERE InterestSavingsRateID IS NOT NULL;

GO

-- Step 12.2: Indexes on Transaction table
CREATE INDEX IX_Transaction_AccountID ON [Transaction](AccountID);
CREATE INDEX IX_Transaction_TransactionDate ON [Transaction](TransactionDate DESC);
CREATE INDEX IX_Transaction_TransactionTypeID ON [Transaction](TransactionTypeID);
CREATE INDEX IX_Transaction_CustomerID ON [Transaction](CustomerID) WHERE CustomerID IS NOT NULL;

GO

-- Step 12.3: Indexes on Customer table
CREATE INDEX IX_Customer_LastName ON Customer(LastName);
CREATE INDEX IX_Customer_Email ON Customer(Email);

GO

-- Step 12.4: Indexes on UserLogin table
CREATE INDEX IX_UserLogin_Username ON UserLogin(Username);
CREATE INDEX IX_UserLogin_CustomerID ON UserLogin(CustomerID) WHERE CustomerID IS NOT NULL;
CREATE INDEX IX_UserLogin_EmployeeID ON UserLogin(EmployeeID) WHERE EmployeeID IS NOT NULL;

-- Step 13.1: Function to get total balance for a customer across all active accounts
GO

CREATE FUNCTION fn_GetCustomerTotalBalance
(
    @CustomerID INT
)
RETURNS DECIMAL(18,2)
AS
BEGIN
    DECLARE @Total DECIMAL(18,2);
    
    SELECT @Total = SUM(a.CurrentBalance)
    FROM Account a
    INNER JOIN CustomerAccount ca ON a.AccountID = ca.AccountID
    WHERE ca.CustomerID = @CustomerID
      AND ca.IsActive = 1
      AND a.AccountStatusID = (SELECT AccountStatusID FROM AccountStatus WHERE StatusName = 'Active');
    
    RETURN ISNULL(@Total, 0);
END;

-- Step 13.2: Function to check if an account is active and allows transactions
GO

CREATE FUNCTION fn_IsAccountActive
(
    @AccountID INT
)
RETURNS BIT
AS
BEGIN
    DECLARE @IsActive BIT = 0;
    
    IF EXISTS (
        SELECT 1
        FROM Account a
        INNER JOIN AccountStatus ast ON a.AccountStatusID = ast.AccountStatusID
        WHERE a.AccountID = @AccountID
          AND ast.AllowsTransactions = 1
    )
        SET @IsActive = 1;
    
    RETURN @IsActive;
END;

-- Step 13.3: Function to calculate projected annual interest for a savings account
GO

CREATE FUNCTION fn_CalculateProjectedInterest
(
    @AccountID INT
)
RETURNS DECIMAL(18,2)
AS
BEGIN
    DECLARE @Interest DECIMAL(18,2) = 0;
    
    SELECT @Interest = a.CurrentBalance * (sir.InterestRateValue / 100.0)
    FROM Account a
    INNER JOIN SavingsInterestRate sir ON a.InterestSavingsRateID = sir.InterestSavingsRateID
    WHERE a.AccountID = @AccountID
      AND a.InterestSavingsRateID IS NOT NULL
      AND sir.IsActive = 1;
    
    RETURN ISNULL(@Interest, 0);
END;
GO

-- Step 14.1: Create database roles
CREATE ROLE BankTeller;
CREATE ROLE BankManager;
CREATE ROLE SystemAdmin;
CREATE ROLE Auditor;
CREATE ROLE WebAppService;

GO

-- Step 14.2: Grant permissions to BankTeller role

-- Execute permissions on procedures
GRANT EXECUTE ON usp_DepositFunds TO BankTeller;
GRANT EXECUTE ON usp_WithdrawFunds TO BankTeller;
GRANT EXECUTE ON usp_TransferFunds TO BankTeller;

-- Select permissions on views
GRANT SELECT ON vw_AccountDetails TO BankTeller;
GRANT SELECT ON vw_CustomerAccountSummary TO BankTeller;
GRANT SELECT ON vw_TransactionHistory TO BankTeller;

-- Select on specific tables
GRANT SELECT ON Customer TO BankTeller;
GRANT SELECT ON Account TO BankTeller;
GRANT SELECT ON [Transaction] TO BankTeller;

-- Deny direct modification on core tables
DENY INSERT, UPDATE, DELETE ON Account TO BankTeller;
DENY INSERT, UPDATE, DELETE ON [Transaction] TO BankTeller;

GO

-- Step 14.3: Grant permissions to BankManager role

-- Inherit BankTeller permissions via role membership (optional, but we'll grant explicitly here for clarity)
GRANT EXECUTE ON usp_DepositFunds TO BankManager;
GRANT EXECUTE ON usp_WithdrawFunds TO BankManager;
GRANT EXECUTE ON usp_TransferFunds TO BankManager;

-- Views access
GRANT SELECT ON vw_AccountDetails TO BankManager;
GRANT SELECT ON vw_CustomerAccountSummary TO BankManager;
GRANT SELECT ON vw_TransactionHistory TO BankManager;
GRANT SELECT ON vw_OverdraftReport TO BankManager;
GRANT SELECT ON vw_FailedTransactionReport TO BankManager;

-- Modify permissions on Customer and Account
GRANT INSERT, UPDATE ON Customer TO BankManager;
GRANT INSERT ON Account TO BankManager;  -- opening new accounts
-- Column-level UPDATE deliberately excludes CurrentBalance: balance changes must
-- go through usp_DepositFunds/usp_WithdrawFunds/usp_TransferFunds so locking,
-- fees, ownership checks and the transaction/audit trail can't be bypassed with
-- a plain UPDATE statement.
GRANT UPDATE ON Account(AccountStatusID, AccountTypeID, InterestSavingsRateID) TO BankManager;
GRANT INSERT, UPDATE, DELETE ON CustomerAccount TO BankManager;

-- Allow viewing and updating interest rates
GRANT SELECT, UPDATE ON SavingsInterestRate TO BankManager;

-- Deny deletion of critical records
DENY DELETE ON Account TO BankManager;
DENY DELETE ON [Transaction] TO BankManager;

GO

-- Step 14.4: Grant read-only permissions to Auditor role
GRANT SELECT ON vw_AccountDetails TO Auditor;
GRANT SELECT ON vw_CustomerAccountSummary TO Auditor;
GRANT SELECT ON vw_TransactionHistory TO Auditor;
GRANT SELECT ON vw_OverdraftReport TO Auditor;
GRANT SELECT ON vw_FailedTransactionReport TO Auditor;

GRANT SELECT ON Customer TO Auditor;
GRANT SELECT ON Account TO Auditor;
GRANT SELECT ON [Transaction] TO Auditor;
GRANT SELECT ON FailedTransactionLog TO Auditor;
GRANT SELECT ON OverdraftLog TO Auditor;
GRANT SELECT ON LoginErrorLog TO Auditor;
GRANT SELECT ON NationalIDAccessLog TO Auditor;
GRANT EXECUTE ON usp_GetCustomerNationalID TO Auditor;

GO

-- Step 14.5: Grant full control to SystemAdmin role
-- SELECT/INSERT/UPDATE/DELETE/EXECUTE are object-scoped permissions and require an
-- ON clause; granting them bare (as in the original script) fails to compile.
-- Schema-scoped grants cover every current and future object under dbo without
-- handing out full database CONTROL (which also covers security administration,
-- e.g. altering permissions/roles) — SystemAdmin gets full data/business access,
-- not database ownership.
GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::dbo TO SystemAdmin;
GRANT EXECUTE ON SCHEMA::dbo TO SystemAdmin;

GO

-- Step 14.6: WebAppService role — the login the application server actually
-- connects with. Deliberately narrower than any of the roles above: the app
-- authenticates end users itself (customers and employees), so it needs direct
-- access to UserLogin/LoginErrorLog that no other role has, but should not be
-- able to touch balances except through the transaction procedures, and must
-- never be able to decrypt NationalID directly (SELECT on the encrypted/hash
-- columns is harmless without certificate access, which this role doesn't have).

-- Authentication
GRANT SELECT ON UserLogin TO WebAppService;
GRANT UPDATE ON UserLogin(FailedLoginAttempts, LastLoginDate, LockoutEndDate, UpdatedAt) TO WebAppService;
GRANT INSERT ON LoginErrorLog TO WebAppService;

-- Reading account/customer/transaction data for the logged-in user
GRANT SELECT ON Customer(CustomerID, FirstName, LastName, DateOfBirth, Email, PhoneNumber,
    AddressLine1, AddressLine2, City, Country, PostalCode, CreatedAt, UpdatedAt) TO WebAppService;
GRANT SELECT ON Employee TO WebAppService;
GRANT SELECT ON Account TO WebAppService;
GRANT SELECT ON AccountType TO WebAppService;
GRANT SELECT ON AccountStatus TO WebAppService;
GRANT SELECT ON CustomerAccount TO WebAppService;
GRANT SELECT ON [Transaction] TO WebAppService;
GRANT SELECT ON TransactionType TO WebAppService;
GRANT SELECT ON vw_AccountDetails TO WebAppService;
GRANT SELECT ON vw_TransactionHistory TO WebAppService;
GRANT SELECT ON vw_CustomerAccountSummary TO WebAppService;

-- Money movement only through the procedures (locking, fees, ownership and
-- employee-authorization checks all live there — see usp_TransferFunds etc.)
GRANT EXECUTE ON usp_DepositFunds TO WebAppService;
GRANT EXECUTE ON usp_WithdrawFunds TO WebAppService;
GRANT EXECUTE ON usp_TransferFunds TO WebAppService;

-- Admin panel: customer, employee, account, and login management, plus reports.
-- Customer NationalID fields are deliberately NOT grantable here — creation goes
-- through usp_AdminCreateCustomer (EXECUTE AS OWNER) so the raw bytes are never
-- writable directly by the app.
GRANT UPDATE ON Customer(FirstName, LastName, DateOfBirth, Email, PhoneNumber,
    AddressLine1, AddressLine2, City, Country, PostalCode, IsActive, UpdatedAt) TO WebAppService;
GRANT EXECUTE ON usp_AdminCreateCustomer TO WebAppService;

GRANT INSERT, UPDATE ON Employee TO WebAppService;

GRANT UPDATE ON Account(AccountStatusID, AccountTypeID, InterestSavingsRateID, UpdatedAt) TO WebAppService;
GRANT EXECUTE ON usp_AdminOpenAccount TO WebAppService;

GRANT INSERT, UPDATE ON CustomerAccount TO WebAppService;

GRANT INSERT ON UserLogin TO WebAppService;
GRANT UPDATE ON UserLogin(IsActive, PasswordHash, FailedLoginAttempts, LockoutEndDate, UpdatedAt) TO WebAppService;

GRANT SELECT ON FailedTransactionLog TO WebAppService;
GRANT SELECT ON OverdraftLog TO WebAppService;
GRANT SELECT ON LoginErrorLog TO WebAppService;
GRANT SELECT ON NationalIDAccessLog TO WebAppService;
GRANT SELECT ON vw_OverdraftReport TO WebAppService;
GRANT SELECT ON vw_FailedTransactionReport TO WebAppService;

GRANT EXECUTE ON usp_GetCustomerNationalID TO WebAppService;

-- The role above only defines permissions; something must actually connect as
-- a member of it. This is the login the Next.js app's DB_USER/DB_PASSWORD
-- point to (see app-web/.env.example) — deliberately not dbo/sysadmin.
-- Uses a CONTAINED database user (password lives in this database, not a
-- server-level login) because CREATE LOGIN must run against the master
-- database on Azure SQL Database — this script never connects there, it only
-- ever runs against SuezCanalAuthorityBank. Contained users work natively on
-- Azure SQL Database; on box SQL Server you additionally need
-- `ALTER DATABASE SuezCanalAuthorityBank SET CONTAINMENT = PARTIAL;` (run once,
-- outside this script, since ALTER DATABASE SET CONTAINMENT requires no other
-- active connections) plus 'contained database authentication' enabled at the
-- server level, or use a traditional CREATE LOGIN (run against master) instead.
CREATE USER WebAppServiceUser WITH PASSWORD = '$(WebAppServicePassword)';
ALTER ROLE WebAppService ADD MEMBER WebAppServiceUser;

-- Step 15.1: Stored Procedure to process monthly interest for savings accounts
GO

CREATE PROCEDURE usp_ProcessMonthlyInterest
    @AuthorizingEmployeeID INT = NULL  -- Optional employee ID for audit
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @AccountID INT;
        DECLARE @CurrentBalance DECIMAL(18,2);
        DECLARE @AnnualRate DECIMAL(5,2);
        DECLARE @MonthlyInterest DECIMAL(18,2);
        DECLARE @InterestTypeID INT = (SELECT TransactionTypeID FROM TransactionType WHERE TransactionTypeName = 'Interest Payment');

        IF @InterestTypeID IS NULL
            THROW 50000, 'Required TransactionType lookup row is missing.', 1;

        -- Cursor to loop through all active savings accounts with interest rate
        DECLARE account_cursor CURSOR LOCAL FOR
            SELECT 
                a.AccountID,
                a.CurrentBalance,
                sir.InterestRateValue
            FROM Account a
            INNER JOIN AccountType at ON a.AccountTypeID = at.AccountTypeID
            INNER JOIN SavingsInterestRate sir ON a.InterestSavingsRateID = sir.InterestSavingsRateID
            WHERE at.AccountTypeName = 'Savings'
              AND a.AccountStatusID = (SELECT AccountStatusID FROM AccountStatus WHERE StatusName = 'Active')
              AND a.CurrentBalance > 0
              AND sir.IsActive = 1;

        OPEN account_cursor;
        FETCH NEXT FROM account_cursor INTO @AccountID, @CurrentBalance, @AnnualRate;

        WHILE @@FETCH_STATUS = 0
        BEGIN
            -- Calculate monthly interest
            SET @MonthlyInterest = ROUND(@CurrentBalance * (@AnnualRate / 100.0 / 12.0), 2);

            IF @MonthlyInterest > 0
            BEGIN
                -- Update account balance
                UPDATE Account
                SET CurrentBalance = CurrentBalance + @MonthlyInterest,
                    UpdatedAt = SYSUTCDATETIME()
                WHERE AccountID = @AccountID;

                -- Log interest transaction
                INSERT INTO [Transaction] (
                    AccountID,
                    TransactionTypeID,
                    Amount,
                    PreviousBalance,
                    NewBalance,
                    Description,
                    EmployeeID
                )
                VALUES (
                    @AccountID,
                    @InterestTypeID,
                    @MonthlyInterest,
                    @CurrentBalance,
                    @CurrentBalance + @MonthlyInterest,
                    'Monthly interest payment - Rate: ' + CAST(@AnnualRate AS NVARCHAR) + '%',
                    @AuthorizingEmployeeID
                );
            END

            FETCH NEXT FROM account_cursor INTO @AccountID, @CurrentBalance, @AnnualRate;
        END

        CLOSE account_cursor;
        DEALLOCATE account_cursor;

        COMMIT TRANSACTION;

        SELECT 'Monthly interest processed successfully.' AS Result;

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;

-- Step 15.2: View summarizing monthly interest payments
GO

CREATE VIEW vw_MonthlyInterestSummary
AS
SELECT 
    c.CustomerID,
    c.FirstName + ' ' + c.LastName AS CustomerName,
    a.AccountID,
    a.CurrentBalance,
    sir.InterestRateValue,
    dbo.fn_CalculateProjectedInterest(a.AccountID) AS ProjectedAnnualInterest,
    ROUND(a.CurrentBalance * (sir.InterestRateValue / 100.0 / 12.0), 2) AS EstimatedMonthlyInterest,
    a.OpenedDate
FROM Account a
INNER JOIN CustomerAccount ca ON a.AccountID = ca.AccountID AND ca.IsActive = 1
INNER JOIN Customer c ON ca.CustomerID = c.CustomerID
INNER JOIN AccountType at ON a.AccountTypeID = at.AccountTypeID
LEFT JOIN SavingsInterestRate sir ON a.InterestSavingsRateID = sir.InterestSavingsRateID AND sir.IsActive = 1
WHERE at.AccountTypeName = 'Savings'
  AND a.AccountStatusID = (SELECT AccountStatusID FROM AccountStatus WHERE StatusName = 'Active');
GO

-- Step 16: Grants that reference Step 15 objects — must come after their
-- CREATE statements above, unlike the rest of Step 14 which comes before them.
GRANT SELECT ON vw_MonthlyInterestSummary TO WebAppService;
GRANT EXECUTE ON usp_ProcessMonthlyInterest TO WebAppService;
