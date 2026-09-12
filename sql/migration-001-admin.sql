-- Migration 001: Admin panel support.
-- Safe to run once against the already-deployed database (local or Azure) —
-- adds new objects/columns only, touches no existing rows.
-- Run this the same way as schema.sql: SQLCMD mode, connected to
-- SuezCanalAuthorityBank directly (no CREATE DATABASE / USE needed here).

SET ANSI_NULLS ON;
SET ANSI_PADDING ON;
SET ANSI_WARNINGS ON;
SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET QUOTED_IDENTIFIER ON;
SET NUMERIC_ROUNDABORT OFF;
GO

-- 1) Customer.IsActive — lets admin deactivate a customer.
ALTER TABLE Customer ADD IsActive BIT NOT NULL DEFAULT 1;
GO

-- 2) Admin customer creation. WebAppService has no direct INSERT on Customer —
-- this is the only path, so NationalID always goes through proper
-- encryption/hashing instead of the app writing raw bytes.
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

-- 3) Admin account creation. Opens a new, zero-balance account and links it
-- to its primary customer in one transaction.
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

-- 4) Expanded WebAppService permissions for the admin panel.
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
GRANT SELECT ON vw_MonthlyInterestSummary TO WebAppService;

GRANT EXECUTE ON usp_ProcessMonthlyInterest TO WebAppService;
GRANT EXECUTE ON usp_GetCustomerNationalID TO WebAppService;
GO
