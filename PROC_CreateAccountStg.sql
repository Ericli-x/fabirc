/*
  dbo.PROC_CreateAccountStg / ACCOUNT.xlsx 実装
  作成日: 2026-11-26
  改訂: 2026-11-26 / Fabric Warehouse非対応のエラー行番号取得を除去。ErrorLineはNULL。
  仕様: 概要、INPUT、OUTPUT、設計、T_DWHIF_ACCOUNT、同例外処理、
        T_DWHIF_DISTRIBUTOR、T_DWHIF_JJBranch、一時テーブル、営業履歴参考。
  出力: dbo.T_account_stg / OUTPUT定義順の84列 / 施設コードごと1行。
  方式: 候補作成、病院例外更新、3区分統合、完全一致重複除去、品質検証、全件置換。
  入力: Redshift由来17表=InputLakehouse.dbo、CSV9表とsystemuser=現Warehouse.dbo。
        systemuserの配置は仕様にないため、dbo.systemuserを接続契約とする。
  日付: @AsOfDate未指定時は日本時間の当日。OpenConversionは当年、階層履歴は当年1月～指定月。
  ログ: 開始はautocommit、成功は業務と同時COMMIT、失敗はROLLBACK後のINSERTとTHROW。
  実行: 外側トランザクションなしのautocommit接続で呼び出す。同一出力への実行は直列化する。
  配置: このALTERだけを1バッチで実行する。00_CREATE_ACCOUNT_TABLES.sqlを先に適用する。
  注意: ALTERは既存定義全体を置き換える。現行定義・引数を控え、差分を確認して反映する。
  検証: SQLロジックのローカルfixture確認は別添。本修正版のFabricコンパイル・実行は未確認。
*/
ALTER PROCEDURE [dbo].[PROC_CreateAccountStg]
    @AsOfDate date = NULL,
    @PipelineRunId varchar(36) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @RunId varchar(36) = CONVERT(varchar(36), NEWID());
    DECLARE @StepName varchar(64) = 'PRECHECK';
    DECLARE @OwnTransaction bit = 0;
    DECLARE @HospitalRows bigint = NULL;
    DECLARE @DistributorRows bigint = NULL;
    DECLARE @JJBranchRows bigint = NULL;
    DECLARE @OutputRows bigint = NULL;
    DECLARE @ValidationError nvarchar(2048);
    SET @AsOfDate = COALESCE(@AsOfDate, CONVERT(date, DATEADD(hour, 9, SYSUTCDATETIME())));

    IF @@TRANCOUNT <> 0
    BEGIN
        ;THROW 52000, 'PROC_CreateAccountStg must be called without an ambient transaction.', 1;
    END;

    BEGIN TRY
        IF OBJECT_ID(N'dbo.T_account_stg', N'U') IS NULL
        BEGIN
            ;THROW 52004, 'dbo.T_account_stg does not exist or is not visible.', 1;
        END;
        IF OBJECT_ID(N'dbo.T_AccountProcessLog', N'U') IS NULL
        BEGIN
            ;THROW 52005, 'dbo.T_AccountProcessLog does not exist or is not visible.', 1;
        END;

        -- 存在だけでなく型・長さ・列順・NULL許容・照合順序を確認し、暗黙変換によるコード損失を防ぐ。
        IF (SELECT COUNT(*) FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.T_account_stg', N'U')) <> 84
           OR EXISTS
        (
            SELECT 1
            FROM (VALUES
            (1, 'jnjjapan_accounttype', 'int', 4, 0),
            (2, 'jnjjapan_accountcode__c', 'varchar', 20, 0),
            (3, 'accountnumber', 'varchar', 20, 1),
            (4, 'name', 'varchar', 160, 0),
            (5, 'jnjjapan_officialname__c', 'varchar', 80, 1),
            (6, 'jnjjapan_accountnameabbr__c', 'varchar', 255, 1),
            (7, 'jnjjapan_managementbodyc', 'int', 4, 1),
            (8, 'jnjjapan_integratedcivilservantflag', 'int', 4, 1),
            (9, 'jnjjapan_totalbedcount__c', 'int', 4, 1),
            (10, 'jnjjapan_postalcode__c', 'varchar', 100, 1),
            (11, 'jnjjapan_state__c', 'varchar', 100, 1),
            (12, 'jnjjapan_city__c', 'varchar', 150, 1),
            (13, 'jnjjapan_street__c', 'varchar', 255, 1),
            (14, 'jnjjapan_representativename__c', 'varchar', 100, 1),
            (15, 'jnjjapan_ultfacilitysegment', 'varchar', 255, 1),
            (16, 'jnjjapan_ulthospitalcodec', 'varchar', 20, 1),
            (17, 'jnjjapan_accountnameult__c', 'varchar', 255, 1),
            (18, 'jnjjapan_officialnameultc', 'varchar', 255, 1),
            (19, 'jnjjapan_postalcodeultc', 'varchar', 100, 1),
            (20, 'jnjjapan_stateultc', 'varchar', 40, 1),
            (21, 'jnjjapan_cityultc', 'varchar', 80, 1),
            (22, 'jnjjapan_streetult__c', 'varchar', 255, 1),
            (23, 'telephone1', 'varchar', 50, 1),
            (24, 'fax', 'varchar', 50, 1),
            (25, 'jnjjapan_accountnamekana__c', 'varchar', 255, 1),
            (26, 'jnjjapan_addresskana__c', 'varchar', 255, 1),
            (27, 'jnjjapan_status__c', 'int', 4, 1),
            (28, 'jnjjapan_hospitaltype__c', 'int', 4, 1),
            (29, 'jnjjapan_clinicaltraininghospital__c', 'bit', 1, 1),
            (30, 'jnjjapan_specialityhospital__c', 'bit', 1, 1),
            (31, 'jnjjapan_distributorname__c', 'varchar', 255, 1),
            (32, 'jnjjapan_headdistributorcode__c', 'varchar', 255, 1),
            (33, 'jnjjapan_headdistributorname__c', 'varchar', 255, 1),
            (34, 'jnjjapan_billtodistributorcode__c', 'varchar', 255, 1),
            (35, 'jnjjapan_billtodistributorflag', 'bit', 1, 1),
            (36, 'jnjjapan_billtodistributorname__c', 'varchar', 255, 1),
            (37, 'jnjjapan_issapmaster', 'bit', 1, 1),
            (38, 'jnjjapan_jisprefecturecode__c', 'varchar', 100, 1),
            (39, 'jnjjapan_btbshiptocode__c', 'varchar', 20, 1),
            (40, 'jnjjapan_mch_flag_ethicon__c', 'bit', 1, 1),
            (41, 'jnjjapan_isorderblock__c', 'bit', 1, 1),
            (42, 'jnjjapan_ismedicinematerial__c', 'bit', 1, 1),
            (43, 'jnjjapan_ispoisonousmaterial__c', 'bit', 1, 1),
            (44, 'jnjjapan_displayinportal', 'bit', 1, 1),
            (45, 'jnjjapan_legacyaccountcode', 'varchar', 100, 1),
            (46, 'jnjjapan_btbaccountgroup', 'varchar', 255, 1),
            (47, 'jnjjapan_btbindustrycode1', 'varchar', 4, 1),
            (48, 'jnjjapan_btbindustrycode2', 'varchar', 4, 1),
            (49, 'jnjjapan_accountmanagermip__c', 'varchar', 36, 1),
            (50, 'jnjjapan_accountmanagerenergy__c', 'varchar', 36, 1),
            (51, 'jnjjapan_accountmanageras__c', 'varchar', 36, 1),
            (52, 'jnjjapan_accountmanagerwc1', 'varchar', 36, 1),
            (53, 'jnjjapan_accountmanagerwc2__c', 'varchar', 36, 1),
            (54, 'jnjjapan_accountmanagerwc3', 'varchar', 36, 1),
            (55, 'jnjjapan_accountmanagerbwc', 'varchar', 36, 1),
            (56, 'jnjjapan_accountmanagerbio2', 'varchar', 36, 1),
            (57, 'jnjjapan_accountmanagerbio3', 'varchar', 36, 1),
            (58, 'jnjjapan_accountmanagercodmancns__c', 'varchar', 36, 1),
            (59, 'jnjjapan_accountmanageresales2', 'varchar', 36, 1),
            (60, 'jnjjapan_accountmanageresales3', 'varchar', 36, 1),
            (61, 'jnjjapan_accountmanagerethicon1', 'varchar', 36, 1),
            (62, 'jnjjapan_accountmanagerethicon2', 'varchar', 36, 1),
            (63, 'jnjjapan_accountmanagerbw__c', 'varchar', 36, 1),
            (64, 'jnjjapan_accountmanager2bw__c', 'varchar', 36, 1),
            (65, 'jnjjapan_accountmanager3bw__c', 'varchar', 36, 1),
            (66, 'jnjjapan_accountmanager4bw__c', 'varchar', 36, 1),
            (67, 'jnjjapan_accountmanagercnv1', 'varchar', 36, 1),
            (68, 'jnjjapan_accountmanagercnv2', 'varchar', 36, 1),
            (69, 'jnjjapan_accountmanagercodmancnv__c', 'varchar', 36, 1),
            (70, 'jnjjapan_responsible_region_energy__c', 'varchar', 200, 1),
            (71, 'jnjjapan_responsibleregionbio__c', 'varchar', 200, 1),
            (72, 'jnjjapan_responsible_region_bw__c', 'varchar', 200, 1),
            (73, 'jnjjapan_responsibleregioncnv__c', 'varchar', 200, 1),
            (74, 'jnjjapan_responsibleregionwc__c', 'varchar', 200, 1),
            (75, 'jnjjapan_responsible_district_energy__c', 'varchar', 200, 1),
            (76, 'jnjjapan_responsibledistrictbio__c', 'varchar', 200, 1),
            (77, 'jnjjapan_responsible_district_bw__c', 'varchar', 200, 1),
            (78, 'jnjjapan_responsibledistrictcnv__c', 'varchar', 200, 1),
            (79, 'jnjjapan_responsibledistrictwc__c', 'varchar', 200, 1),
            (80, 'jnjjapan_accountmanagerhistorymip__c', 'varchar', -1, 1),
            (81, 'jnjjapan_accountmanagerhistorywc1', 'varchar', -1, 1),
            (82, 'jnjjapan_accountmanagerhistorycordisc', 'varchar', -1, 1),
            (83, 'jnjjapan_accountmanagerhistorybwc', 'varchar', -1, 1),
            (84, 'jnjjapan_accountmanagerhistorycodmancnvc', 'varchar', -1, 1)
            ) AS e(Ordinal, ColumnName, DataType, MaxLengthBytes, IsNullable)
            LEFT JOIN sys.columns AS c
                ON c.object_id = OBJECT_ID(N'dbo.T_account_stg', N'U') AND c.name = e.ColumnName
            LEFT JOIN sys.types AS t ON t.user_type_id = c.user_type_id
            WHERE c.name IS NULL OR c.column_id <> e.Ordinal OR t.name <> e.DataType
               OR c.max_length <> e.MaxLengthBytes OR c.is_nullable <> e.IsNullable
               OR (e.DataType = 'varchar' AND COALESCE(c.collation_name, '') <> 'Latin1_General_100_BIN2_UTF8')
        )
        BEGIN
            ;THROW 52006, 'T_account_stg schema differs from ACCOUNT.xlsx. Apply the specified 84-column DDL after reviewing existing data.', 1;
        END;

        INSERT INTO [dbo].[T_AccountProcessLog] (RunId, PipelineRunId, ProcedureName, StepName, EventType, EventTimeUtc, AsOfDate, HospitalRows, DistributorRows, JJBranchRows, OutputRows, ErrorNumber, ErrorLine, ErrorMessage)
        VALUES (@RunId, @PipelineRunId, 'dbo.PROC_CreateAccountStg', @StepName, 'STARTED', SYSUTCDATETIME(), @AsOfDate, NULL, NULL, NULL, NULL, NULL, NULL, NULL);

        BEGIN TRANSACTION;
        SET @OwnTransaction = 1;

        -- 一時テーブル!A1:H85: 直送先、郵便番号、MCH、帳合先、ライセンス
        SET @StepName = 'BUILD_SUPPORT_TABLES';

        -- NOT INのNULLによる全件除外を防ぐ。除外リストの不正値はデータエラーとして通知。
        IF EXISTS (SELECT 1 FROM [dbo].[T_Amberjack_CodeList] WHERE [CustomerNumber] IS NULL)
        BEGIN
            ;THROW 52001, 'T_Amberjack_CodeList.CustomerNumber contains NULL.', 1;
        END;

        CREATE TABLE [#ShipTo]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [btbshiptocode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);

        ;WITH ShipCodes AS
        (
            SELECT
                CASE WHEN LEN(CONVERT(varchar(max), s.adrc_sort2)) > 10
                     THEN LEFT(CONVERT(varchar(max), s.adrc_sort2), 10)
                     ELSE RIGHT(REPLICATE('0', 10) + CONVERT(varchar(max), s.adrc_sort2), 10)
                END AS hospitalcode,
                CONVERT(varchar(max), s.kna1_kunnr) AS btbshiptocode
            FROM [InputLakehouse].[dbo].[jp_stg_btb_customermain] AS s
            WHERE s.kna1_ktokd = 'Z006'
              AND s.kna1_bran1 = '0700'
              AND LEN(CONVERT(varchar(max), s.adrc_sort2)) >= 8
        )
        INSERT INTO [#ShipTo] (hospitalcode, btbshiptocode)
        SELECT hospitalcode, MIN(btbshiptocode)
        FROM ShipCodes
        GROUP BY hospitalcode;

        CREATE TABLE [#Postcode1]
        (
            [nationwidemunicipalgovernmentcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [prefecturenamekanji] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [citywardtownvillagenamekanji] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);

        -- 仕様は市区町村名の一意性を条件とする。都道府県名が競合するデータを任意選択しない。
        IF EXISTS
        (
            SELECT nationwidemunicipalgovernmentcode
            FROM [InputLakehouse].[dbo].[jp_dw_postcode_dim]
            GROUP BY nationwidemunicipalgovernmentcode
            HAVING COUNT(DISTINCT citywardtownvillagenamekanji) = 1
               AND COUNT(DISTINCT prefecturenamekanji) > 1
        )
        BEGIN
            ;THROW 52002, 'Postcode1 has conflicting prefecture names for one municipality code.', 1;
        END;

        INSERT INTO [#Postcode1]
            (nationwidemunicipalgovernmentcode, prefecturenamekanji, citywardtownvillagenamekanji)
        SELECT nationwidemunicipalgovernmentcode, MAX(prefecturenamekanji), MAX(citywardtownvillagenamekanji)
        FROM [InputLakehouse].[dbo].[jp_dw_postcode_dim]
        GROUP BY nationwidemunicipalgovernmentcode
        HAVING COUNT(DISTINCT citywardtownvillagenamekanji) = 1;

        CREATE TABLE [#Postcode2]
        (
            [postcode7digits] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [prefecturenamekanji] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [citywardtownvillagenamekanji] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);

        IF EXISTS
        (
            SELECT postcode7digits
            FROM [InputLakehouse].[dbo].[jp_dw_postcode_dim]
            GROUP BY postcode7digits
            HAVING COUNT(DISTINCT citywardtownvillagenamekanji) = 1
               AND COUNT(DISTINCT prefecturenamekanji) > 1
        )
        BEGIN
            ;THROW 52003, 'Postcode2 has conflicting prefecture names for one postal code.', 1;
        END;

        INSERT INTO [#Postcode2] (postcode7digits, prefecturenamekanji, citywardtownvillagenamekanji)
        SELECT postcode7digits, MAX(prefecturenamekanji), MAX(citywardtownvillagenamekanji)
        FROM [InputLakehouse].[dbo].[jp_dw_postcode_dim]
        GROUP BY postcode7digits
        HAVING COUNT(DISTINCT citywardtownvillagenamekanji) = 1;

        CREATE TABLE [#Mch]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [mch_flag_ethicon] bit NOT NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);

        INSERT INTO [#Mch] (hospitalcode, mch_flag_ethicon)
        SELECT hospitalcode,
               CONVERT(bit, MAX(CASE WHEN salesdepartmentcode IN ('32EE000','32EN000','32ES100')
                                          AND hospdeptgrp3level1id = '05010_MCH'
                                     THEN 1 ELSE 0 END))
        FROM [InputLakehouse].[dbo].[jp_dw_hospitaldeptrelation_mms_dim]
        GROUP BY hospitalcode;

        CREATE TABLE [#BillTo]
        (
            [distributorcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [billtodistributorcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [billtodistributorname] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [billtodistributorflag] bit NOT NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);

        INSERT INTO [#BillTo]
            (distributorcode, billtodistributorcode, billtodistributorname, billtodistributorflag)
        SELECT DISTINCT cp.knvp_kunnr, cp.knvp_kunn2, d.distributornamekanji,
               CONVERT(bit, CASE WHEN cp.knvp_kunn2 = cp.knvp_kunnr THEN 1 ELSE 0 END)
        FROM [InputLakehouse].[dbo].[jp_dw_btb_customerpartner] AS cp
        LEFT JOIN [InputLakehouse].[dbo].[jp_dw_distributor_dim] AS d
            ON cp.knvp_kunn2 = d.distributorcode
        WHERE cp.knvp_parvw = 'RE';

        CREATE TABLE [#Medicine]
        (
            [distributorcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        INSERT INTO [#Medicine] (distributorcode)
        SELECT DISTINCT distributorcode
        FROM [InputLakehouse].[dbo].[jp_dw_gts_licenseddistributor_dim]
        WHERE medicineorpoisonousmaterial = 'JP03'
          AND effectiveenddate = CONVERT(datetime2(6), '9999-12-30T00:00:00', 126);

        CREATE TABLE [#Poison]
        (
            [distributorcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        INSERT INTO [#Poison] (distributorcode)
        SELECT DISTINCT distributorcode
        FROM [InputLakehouse].[dbo].[jp_dw_gts_licenseddistributor_dim]
        WHERE medicineorpoisonousmaterial = 'JP02'
          AND effectiveenddate = CONVERT(datetime2(6), '9999-12-30T00:00:00', 126);

        -- 一時テーブル!A87:H115、T_DWHIF_ACCOUNT!F67:H97
        SET @StepName = 'BUILD_CURRENT_REPRESENTATIVES';

        CREATE TABLE [#OpenConversion]
        (
            [open_code] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [after_conversion_code] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        INSERT INTO [#OpenConversion] (open_code, after_conversion_code)
        SELECT DISTINCT CONVERT(varchar(max), open_code), CONVERT(varchar(max), after_conversion_code)
        FROM [InputLakehouse].[dbo].[eth_s3_open_conversion]
        WHERE fiscalyear = YEAR(@AsOfDate);

        IF EXISTS
        (
            SELECT open_code FROM [#OpenConversion]
            WHERE open_code IS NOT NULL
            GROUP BY open_code HAVING COUNT_BIG(*) > 1
        )
        BEGIN
            ;THROW 52010, 'OpenConversion has conflicting after_conversion_code values for one open_code.', 1;
        END;

        CREATE TABLE [#PrimaryRep]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [franchisecode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [wwid] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        INSERT INTO [#PrimaryRep] (hospitalcode, franchisecode, wwid)
        SELECT o.hospitalcode, o.franchisecode,
               COALESCE(c.after_conversion_code, CONVERT(varchar(max), o.wwid))
        FROM [InputLakehouse].[dbo].[jp_dw_organizationsalesrephospitalhierarchy_sellincurrent] AS o
        LEFT JOIN [#OpenConversion] AS c
            ON CONVERT(varchar(max), o.salesrepcode) COLLATE Latin1_General_100_BIN2_UTF8 = c.open_code
        WHERE o.salesrepnamekanji NOT LIKE N'%★%';

        CREATE TABLE [#SecondaryRep]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [franchisecode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [salesreptitle] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [salesdepartmentcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [salesrepcategory] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [wwid] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        INSERT INTO [#SecondaryRep]
            (hospitalcode, franchisecode, salesreptitle, salesdepartmentcode, salesrepcategory, wwid)
        SELECT o.hospitalcode, o.franchisecode, o.salesreptitle, o.salesdepartmentcode,
               CONVERT(varchar(max), o.salesrepcategory),
               COALESCE(c.after_conversion_code, CONVERT(varchar(max), o.wwid))
        FROM [InputLakehouse].[dbo].[onemed_s3_dualsalesrephospitalmaster_history] AS o
        LEFT JOIN [#OpenConversion] AS c
            ON CONVERT(varchar(max), o.wwid) COLLATE Latin1_General_100_BIN2_UTF8 = c.open_code
        WHERE o.currentstatus = 1 AND o.erpsystem = 'BtB';

        CREATE TABLE [#RepCandidate]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [RoleCode] varchar(16) NOT NULL,
            [wwid] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NOT NULL,
            [SourcePriority] int NOT NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);

        -- AS1は副担当category=1を優先し、WWIDが空のときだけ主担当へフォールバック。
        -- ユーザーの未解決を理由に、選定済み担当を別の担当者へ置き換えない。
        INSERT INTO [#RepCandidate] (hospitalcode, RoleCode, wwid, SourcePriority)
        SELECT hospitalcode,
               CASE franchisecode WHEN 'EEJ' THEN 'AS1' WHEN 'ESJ' THEN 'WC1'
                                   WHEN 'EBJ' THEN 'BIO1' WHEN 'IBJ' THEN 'EP1'
                                   WHEN 'IQJ' THEN 'NV1' END,
               TRIM(wwid), CASE WHEN franchisecode = 'EEJ' THEN 2 ELSE 1 END
        FROM [#PrimaryRep]
        WHERE franchisecode IN ('EEJ','ESJ','EBJ','IBJ','IQJ')
          AND NULLIF(TRIM(wwid), '') IS NOT NULL;

        INSERT INTO [#RepCandidate] (hospitalcode, RoleCode, wwid, SourcePriority)
        SELECT hospitalcode, 'AS1', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'EEJ' AND salesrepcategory = '1' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'AS2', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'EEJ' AND salesrepcategory = '2' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'AS3', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'EEJ' AND salesreptitle = 'AS' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'WC2', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'ESJ' AND salesreptitle = 'OR' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'WC3', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'ESJ' AND salesreptitle = 'AS' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'BIO2', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'EBJ' AND salesreptitle = 'C' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'BIO3', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'EBJ' AND salesreptitle = 'AS' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'ESALES1', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode IN ('EEJ','ENJ') AND salesreptitle = 'eS' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'ESALES2', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'ESJ' AND salesreptitle = 'eS' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'ESALES3', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'EBJ' AND salesreptitle = 'eS' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'SURGERY1', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'EEJ' AND salesreptitle = 'ML' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'SURGERY2', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'ESJ' AND salesreptitle = 'H' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'EP2', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'IBJ' AND salesrepcategory = '2' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'EP3', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'IBJ' AND salesrepcategory = '3' AND NULLIF(TRIM(wwid),'') IS NOT NULL
        UNION ALL
        SELECT hospitalcode, 'EP4', TRIM(wwid), 1 FROM [#SecondaryRep]
        WHERE franchisecode = 'IBJ' AND salesrepcategory = '4' AND NULLIF(TRIM(wwid),'') IS NOT NULL;

        CREATE TABLE [#RepChosen]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [RoleCode] varchar(16) NOT NULL,
            [wwid] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NOT NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        ;WITH Ranked AS
        (
            SELECT hospitalcode, RoleCode, wwid,
                   ROW_NUMBER() OVER
                       (PARTITION BY hospitalcode, RoleCode ORDER BY SourcePriority, wwid DESC) AS rn
            FROM [#RepCandidate]
        )
        INSERT INTO [#RepChosen] (hospitalcode, RoleCode, wwid)
        SELECT hospitalcode, RoleCode, wwid FROM Ranked WHERE rn = 1;

        -- T_DWHIF_ACCOUNT!G13: systemuserのwwidからGUIDと組織名を解決する。
        -- systemuserの配置はINPUT一覧にないため、同じWarehouseのdbo.systemuserを接続契約とする。
        CREATE TABLE [#UserMap]
        (
            [wwid] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NOT NULL,
            [systemuserid] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [RegionName] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [DistrictName] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        INSERT INTO [#UserMap] (wwid, systemuserid, RegionName, DistrictName)
        SELECT DISTINCT TRIM(CONVERT(varchar(max), s.wwid)),
               CONVERT(varchar(max), s.systemuserid), s.jnjjapan_org_level4, s.jnjjapan_org_level5
        FROM [dbo].[systemuser] AS s
        WHERE s.wwid IS NOT NULL
          AND EXISTS
          (
              SELECT 1 FROM [#RepChosen] AS r
              WHERE r.wwid = TRIM(CONVERT(varchar(max), s.wwid)) COLLATE Latin1_General_100_BIN2_UTF8
          );

        IF EXISTS (SELECT wwid FROM [#UserMap] GROUP BY wwid HAVING COUNT_BIG(*) > 1)
        BEGIN
            ;THROW 52011, 'systemuser has conflicting GUID or organization values for one selected WWID.', 1;
        END;
        IF EXISTS
        (
            SELECT 1 FROM [#UserMap]
            WHERE systemuserid IS NULL OR DATALENGTH(systemuserid) <> 36
               OR TRY_CONVERT(uniqueidentifier, systemuserid) IS NULL
        )
        BEGIN
            ;THROW 52012, 'A selected systemuser.systemuserid is not a 36-character GUID.', 1;
        END;

        CREATE TABLE [#RepResolved]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [RoleCode] varchar(16) NOT NULL,
            [wwid] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NOT NULL,
            [systemuserid] varchar(36) NULL,
            [RegionName] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [DistrictName] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        INSERT INTO [#RepResolved] (hospitalcode, RoleCode, wwid, systemuserid, RegionName, DistrictName)
        SELECT r.hospitalcode, r.RoleCode, r.wwid,
               CONVERT(varchar(36), TRY_CONVERT(uniqueidentifier, u.systemuserid)),
               u.RegionName, u.DistrictName
        FROM [#RepChosen] AS r
        LEFT JOIN [#UserMap] AS u ON r.wwid = u.wwid;

        CREATE TABLE [#RepWide]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagermip__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerenergy__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanageras__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerwc1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerwc2__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerwc3] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbwc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbio2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbio3] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercodmancns__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanageresales2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanageresales3] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerethicon1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerethicon2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanager2bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanager3bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanager4bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercnv1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercnv2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercodmancnv__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_region_energy__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibleregionbio__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_region_bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibleregioncnv__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibleregionwc__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_district_energy__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibledistrictbio__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_district_bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibledistrictcnv__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibledistrictwc__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        INSERT INTO [#RepWide]
        (
            hospitalcode,
            [jnjjapan_accountmanagermip__c],
            [jnjjapan_accountmanagerenergy__c],
            [jnjjapan_accountmanageras__c],
            [jnjjapan_accountmanagerwc1],
            [jnjjapan_accountmanagerwc2__c],
            [jnjjapan_accountmanagerwc3],
            [jnjjapan_accountmanagerbwc],
            [jnjjapan_accountmanagerbio2],
            [jnjjapan_accountmanagerbio3],
            [jnjjapan_accountmanagercodmancns__c],
            [jnjjapan_accountmanageresales2],
            [jnjjapan_accountmanageresales3],
            [jnjjapan_accountmanagerethicon1],
            [jnjjapan_accountmanagerethicon2],
            [jnjjapan_accountmanagerbw__c],
            [jnjjapan_accountmanager2bw__c],
            [jnjjapan_accountmanager3bw__c],
            [jnjjapan_accountmanager4bw__c],
            [jnjjapan_accountmanagercnv1],
            [jnjjapan_accountmanagercnv2],
            [jnjjapan_accountmanagercodmancnv__c],
            [jnjjapan_responsible_region_energy__c],
            [jnjjapan_responsibleregionbio__c],
            [jnjjapan_responsible_region_bw__c],
            [jnjjapan_responsibleregioncnv__c],
            [jnjjapan_responsibleregionwc__c],
            [jnjjapan_responsible_district_energy__c],
            [jnjjapan_responsibledistrictbio__c],
            [jnjjapan_responsible_district_bw__c],
            [jnjjapan_responsibledistrictcnv__c],
            [jnjjapan_responsibledistrictwc__c]
        )
        SELECT hospitalcode,
            MAX(CASE WHEN RoleCode = 'AS1' THEN systemuserid END) AS [jnjjapan_accountmanagermip__c],
            MAX(CASE WHEN RoleCode = 'AS2' THEN systemuserid END) AS [jnjjapan_accountmanagerenergy__c],
            MAX(CASE WHEN RoleCode = 'AS3' THEN systemuserid END) AS [jnjjapan_accountmanageras__c],
            MAX(CASE WHEN RoleCode = 'WC1' THEN systemuserid END) AS [jnjjapan_accountmanagerwc1],
            MAX(CASE WHEN RoleCode = 'WC2' THEN systemuserid END) AS [jnjjapan_accountmanagerwc2__c],
            MAX(CASE WHEN RoleCode = 'WC3' THEN systemuserid END) AS [jnjjapan_accountmanagerwc3],
            MAX(CASE WHEN RoleCode = 'BIO1' THEN systemuserid END) AS [jnjjapan_accountmanagerbwc],
            MAX(CASE WHEN RoleCode = 'BIO2' THEN systemuserid END) AS [jnjjapan_accountmanagerbio2],
            MAX(CASE WHEN RoleCode = 'BIO3' THEN systemuserid END) AS [jnjjapan_accountmanagerbio3],
            MAX(CASE WHEN RoleCode = 'ESALES1' THEN systemuserid END) AS [jnjjapan_accountmanagercodmancns__c],
            MAX(CASE WHEN RoleCode = 'ESALES2' THEN systemuserid END) AS [jnjjapan_accountmanageresales2],
            MAX(CASE WHEN RoleCode = 'ESALES3' THEN systemuserid END) AS [jnjjapan_accountmanageresales3],
            MAX(CASE WHEN RoleCode = 'SURGERY1' THEN systemuserid END) AS [jnjjapan_accountmanagerethicon1],
            MAX(CASE WHEN RoleCode = 'SURGERY2' THEN systemuserid END) AS [jnjjapan_accountmanagerethicon2],
            MAX(CASE WHEN RoleCode = 'EP1' THEN systemuserid END) AS [jnjjapan_accountmanagerbw__c],
            MAX(CASE WHEN RoleCode = 'EP2' THEN systemuserid END) AS [jnjjapan_accountmanager2bw__c],
            MAX(CASE WHEN RoleCode = 'EP3' THEN systemuserid END) AS [jnjjapan_accountmanager3bw__c],
            MAX(CASE WHEN RoleCode = 'EP4' THEN systemuserid END) AS [jnjjapan_accountmanager4bw__c],
            MAX(CASE WHEN RoleCode = 'NV1' THEN systemuserid END) AS [jnjjapan_accountmanagercnv1],
            MAX(CASE WHEN RoleCode = 'NV1' THEN systemuserid END) AS [jnjjapan_accountmanagercnv2],
            MAX(CASE WHEN RoleCode = 'NV1' THEN systemuserid END) AS [jnjjapan_accountmanagercodmancnv__c],
            MAX(CASE WHEN RoleCode = 'AS1' THEN RegionName END) AS [jnjjapan_responsible_region_energy__c],
            MAX(CASE WHEN RoleCode = 'BIO1' THEN RegionName END) AS [jnjjapan_responsibleregionbio__c],
            MAX(CASE WHEN RoleCode = 'EP1' THEN RegionName END) AS [jnjjapan_responsible_region_bw__c],
            MAX(CASE WHEN RoleCode = 'NV1' THEN RegionName END) AS [jnjjapan_responsibleregioncnv__c],
            MAX(CASE WHEN RoleCode = 'WC1' THEN RegionName END) AS [jnjjapan_responsibleregionwc__c],
            MAX(CASE WHEN RoleCode = 'AS1' THEN DistrictName END) AS [jnjjapan_responsible_district_energy__c],
            MAX(CASE WHEN RoleCode = 'BIO1' THEN DistrictName END) AS [jnjjapan_responsibledistrictbio__c],
            MAX(CASE WHEN RoleCode = 'EP1' THEN DistrictName END) AS [jnjjapan_responsible_district_bw__c],
            MAX(CASE WHEN RoleCode = 'NV1' THEN DistrictName END) AS [jnjjapan_responsibledistrictcnv__c],
            MAX(CASE WHEN RoleCode = 'WC1' THEN DistrictName END) AS [jnjjapan_responsibledistrictwc__c]
        FROM [#RepResolved]
        GROUP BY hospitalcode;

        SET @StepName = 'BUILD_REPRESENTATIVE_HISTORY';

        /*
          ACCOUNT.xlsx「一時テーブル」117～139行 /「【参考】T_営業担当者履歴」
          Procedure内へ挿入する営業担当履歴の作成処理。
          前提変数: @AsOfDate date。外側のTRY/CATCH・TRANSACTIONは呼出し元が管理する。
          結果: #SalesHistory(hospitalcode, franchisecode, salesrephistory)。
          原文の表記差はT_DWHIF_ACCOUNT!F98:F102の「XX yyyy/MM~ name」を採用する。
          同月の担当名/headerに優先規則はないため、完全一致以外の重複はエラーにする。
        */
        IF @AsOfDate IS NULL
        BEGIN
            ;THROW 52020, 'Account history requires a non-null AsOfDate.', 1;
        END;

        CREATE TABLE [#AccountHistoryRaw]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [franchisecode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [header_value] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [yearmonth_text] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [salesrepnamekanji] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [source_name] varchar(128) COLLATE Latin1_General_100_BIN2_UTF8 NOT NULL
        )
        WITH (DISTRIBUTION = ROUND_ROBIN);

        -- 現在年1月～指定月。SharePoint側へこの期間条件は適用しない。
        INSERT INTO [#AccountHistoryRaw]
            (hospitalcode, franchisecode, header_value, yearmonth_text, salesrepnamekanji, source_name)
        SELECT
            CONVERT(varchar(max), o.hospitalcode),
            CONVERT(varchar(max), o.franchisecode),
            LEFT(CONVERT(varchar(max), o.franchisecode), 2),
            LTRIM(RTRIM(CONVERT(varchar(max), o.fiscalyearmonth, 126))),
            CONVERT(varchar(max), o.salesrepnamekanji COLLATE Latin1_General_100_BIN2_UTF8),
            'jp_dw_organizationsalesrephospitalhierarchy'
        FROM [InputLakehouse].[dbo].[jp_dw_organizationsalesrephospitalhierarchy] AS o
        INNER JOIN [InputLakehouse].[dbo].[onemed_franchisemaster] AS f
            ON o.franchisecode = f.franchisecode
        WHERE f.activeflag = 1
          -- H133の意図「担当者不明を含まない」と参考F13/D27のNULL履歴を両立する。
          -- NULLを不明文字列と扱わず、NULLへの変更も後段の履歴比較まで残す。
          AND NOT (COALESCE(f.medfranchisecode, '') = 'ETH'
                   AND COALESCE(o.salesrepnamekanji, N'') LIKE N'%担当者不明%')
          AND o.fiscalyear = YEAR(@AsOfDate)
          AND o.fiscalmonth BETWEEN 1 AND MONTH(@AsOfDate);

        -- INPUT!D24:F24の32EN000表は統合・廃止予定で、明示されたUNION対象は以下6表。
        INSERT INTO [#AccountHistoryRaw]
            (hospitalcode, franchisecode, header_value, yearmonth_text, salesrepnamekanji, source_name)
        SELECT
            sp.HospitalCode,
            CASE
                WHEN sp.SalesDepartmentCode IN ('32EB100', '32SS100') THEN 'EBJ'
                WHEN sp.SalesDepartmentCode = '32EE000' THEN 'EEJ'
                WHEN sp.SalesDepartmentCode = '32EN000' THEN 'ENJ'
                WHEN sp.SalesDepartmentCode IN ('32ES100', '32MW100') THEN 'ESJ'
                WHEN sp.SalesDepartmentCode = '32IB100' THEN 'IBJ'
                ELSE ''
            END,
            CASE
                WHEN sp.SalesDepartmentCode = '32MW100' THEN 'WM'
                WHEN sp.SalesDepartmentCode = '32SS100' THEN 'SS'
                WHEN sp.SalesDepartmentCode IN ('32EB100', '32SS100') THEN 'EB'
                WHEN sp.SalesDepartmentCode = '32EE000' THEN 'EE'
                WHEN sp.SalesDepartmentCode = '32EN000' THEN 'EN'
                WHEN sp.SalesDepartmentCode IN ('32ES100', '32MW100') THEN 'ES'
                WHEN sp.SalesDepartmentCode = '32IB100' THEN 'IB'
                ELSE ''
            END,
            sp.YearMonthText,
            sp.RepName,
            sp.SourceName
        FROM
        (
            SELECT CONVERT(varchar(max), HospitalCode) AS HospitalCode,
                   CONVERT(varchar(max), SalesDepartmentCode) AS SalesDepartmentCode,
                   LTRIM(RTRIM(CONVERT(varchar(max), [YearMonth], 126))) AS YearMonthText,
                   CONVERT(varchar(max), RepName COLLATE Latin1_General_100_BIN2_UTF8) AS RepName,
                   'T_AccountManagerHistory_32EE000' AS SourceName
            FROM [dbo].[T_AccountManagerHistory_32EE000]
            UNION ALL
            SELECT CONVERT(varchar(max), HospitalCode), CONVERT(varchar(max), SalesDepartmentCode),
                   LTRIM(RTRIM(CONVERT(varchar(max), [YearMonth], 126))),
                   CONVERT(varchar(max), RepName COLLATE Latin1_General_100_BIN2_UTF8),
                   'T_AccountManagerHistory_32EB100'
            FROM [dbo].[T_AccountManagerHistory_32EB100]
            UNION ALL
            SELECT CONVERT(varchar(max), HospitalCode), CONVERT(varchar(max), SalesDepartmentCode),
                   LTRIM(RTRIM(CONVERT(varchar(max), [YearMonth], 126))),
                   CONVERT(varchar(max), RepName COLLATE Latin1_General_100_BIN2_UTF8),
                   'T_AccountManagerHistory_32SS100'
            FROM [dbo].[T_AccountManagerHistory_32SS100]
            UNION ALL
            SELECT CONVERT(varchar(max), HospitalCode), CONVERT(varchar(max), SalesDepartmentCode),
                   LTRIM(RTRIM(CONVERT(varchar(max), [YearMonth], 126))),
                   CONVERT(varchar(max), RepName COLLATE Latin1_General_100_BIN2_UTF8),
                   'T_AccountManagerHistory_32ES100'
            FROM [dbo].[T_AccountManagerHistory_32ES100]
            UNION ALL
            SELECT CONVERT(varchar(max), HospitalCode), CONVERT(varchar(max), SalesDepartmentCode),
                   LTRIM(RTRIM(CONVERT(varchar(max), [YearMonth], 126))),
                   CONVERT(varchar(max), RepName COLLATE Latin1_General_100_BIN2_UTF8),
                   'T_AccountManagerHistory_32MW100'
            FROM [dbo].[T_AccountManagerHistory_32MW100]
            UNION ALL
            SELECT CONVERT(varchar(max), HospitalCode), CONVERT(varchar(max), SalesDepartmentCode),
                   LTRIM(RTRIM(CONVERT(varchar(max), [YearMonth], 126))),
                   CONVERT(varchar(max), RepName COLLATE Latin1_General_100_BIN2_UTF8),
                   'T_AccountManagerHistory_32IB100'
            FROM [dbo].[T_AccountManagerHistory_32IB100]
        ) AS sp;

        -- 入力値を変換時の切捨てで救済しない。日時の許容文字長はISO形式の範囲を含む50。
        IF EXISTS
        (
            SELECT 1 FROM [#AccountHistoryRaw]
            WHERE DATALENGTH(yearmonth_text) > 50
        )
        BEGIN
            ;THROW 52021, 'Account history contains an invalid or overlong YearMonth value.', 1;
        END;

        IF EXISTS
        (
            SELECT 1 FROM [#AccountHistoryRaw]
            WHERE DATALENGTH(franchisecode) > 10 OR DATALENGTH(header_value) > 10
        )
        BEGIN
            ;THROW 52023, 'Account history franchise or header exceeds the defined byte length.', 1;
        END;

        CREATE TABLE [#AccountHistoryParsed]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [franchisecode] varchar(10) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [header_value] varchar(10) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [MonthStart] date NULL,
            [salesrepnamekanji] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [source_name] varchar(128) COLLATE Latin1_General_100_BIN2_UTF8 NOT NULL,
            [yearmonth_text] varchar(50) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        )
        WITH (DISTRIBUTION = ROUND_ROBIN);

        -- YYYYMM / yyyy/MM / yyyy-MM / yyyy-MM-dd[時刻] / yyyy/MM/dd[時刻]。
        -- 実際のdate/datetime列はCONVERT(...,126)でISO文字列にしてから同じ処理へ通す。
        INSERT INTO [#AccountHistoryParsed]
            (hospitalcode, franchisecode, header_value, MonthStart, salesrepnamekanji, source_name, yearmonth_text)
        SELECT
            r.hospitalcode,
            r.franchisecode,
            r.header_value,
            CASE
                WHEN LEN(r.yearmonth_text) = 6
                 AND r.yearmonth_text NOT LIKE '%[^0-9]%'
                THEN TRY_CONVERT(date, CONVERT(varchar(6), r.yearmonth_text) + '01', 112)

                WHEN LEN(r.yearmonth_text) = 7
                 AND SUBSTRING(r.yearmonth_text, 5, 1) IN ('/', '-')
                 AND REPLACE(REPLACE(r.yearmonth_text, '/', ''), '-', '') NOT LIKE '%[^0-9]%'
                THEN TRY_CONVERT(date, LEFT(r.yearmonth_text, 4) + SUBSTRING(r.yearmonth_text, 6, 2) + '01', 112)

                WHEN LEN(r.yearmonth_text) >= 10
                 AND SUBSTRING(r.yearmonth_text, 5, 1) IN ('/', '-')
                 AND SUBSTRING(r.yearmonth_text, 8, 1) = SUBSTRING(r.yearmonth_text, 5, 1)
                 AND (LEN(r.yearmonth_text) = 10 OR SUBSTRING(r.yearmonth_text, 11, 1) IN ('T', ' '))
                 AND COALESCE(
                     TRY_CONVERT(datetime2(6), REPLACE(CONVERT(varchar(50), r.yearmonth_text), '/', '-'), 126),
                     TRY_CONVERT(datetime2(6), REPLACE(CONVERT(varchar(50), r.yearmonth_text), '/', '-'), 121)
                 ) IS NOT NULL
                THEN TRY_CONVERT(date, LEFT(r.yearmonth_text, 4) + SUBSTRING(r.yearmonth_text, 6, 2) + '01', 112)
                ELSE NULL
            END,
            r.salesrepnamekanji,
            r.source_name,
            r.yearmonth_text
        FROM [#AccountHistoryRaw] AS r;

        IF EXISTS (SELECT 1 FROM [#AccountHistoryParsed] WHERE MonthStart IS NULL)
        BEGIN
            DECLARE @AccountHistoryDateError nvarchar(2048);
            SELECT TOP (1) @AccountHistoryDateError = CONCAT(
                N'Invalid YearMonth in ', source_name,
                N'; hospitalcode=', COALESCE(LEFT(hospitalcode, 100), '<NULL>'),
                N'; value=', COALESCE(yearmonth_text, '<NULL>'))
            FROM [#AccountHistoryParsed]
            WHERE MonthStart IS NULL
            ORDER BY source_name, hospitalcode;
            ;THROW 52021, @AccountHistoryDateError, 1;
        END;

        CREATE TABLE [#AccountHistoryDistinct]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [franchisecode] varchar(10) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [header_value] varchar(10) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [MonthStart] date NOT NULL,
            [salesrepnamekanji] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        )
        WITH (DISTRIBUTION = ROUND_ROBIN);

        INSERT INTO [#AccountHistoryDistinct]
            (hospitalcode, franchisecode, header_value, MonthStart, salesrepnamekanji)
        SELECT DISTINCT hospitalcode, franchisecode, header_value, MonthStart, salesrepnamekanji
        FROM [#AccountHistoryParsed];

        -- 同月の担当者名が同じでもheaderが異なれば、当時名称の決定規則がないため停止。
        IF EXISTS
        (
            SELECT 1
            FROM [#AccountHistoryDistinct]
            GROUP BY hospitalcode, franchisecode, MonthStart
            HAVING COUNT_BIG(*) > 1
        )
        BEGIN
            ;THROW 52022, 'Conflicting account history rows exist for the same hospital, franchise and month; no winner is specified.', 1;
        END;

        CREATE TABLE [#SalesHistory]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [franchisecode] varchar(10) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [salesrephistory] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        )
        WITH (DISTRIBUTION = ROUND_ROBIN);

        -- BEGIN HISTORY_CHANGE_CTES
        ;WITH SequencedHistory AS
        (
            SELECT hospitalcode, franchisecode, header_value, MonthStart, salesrepnamekanji,
                   ROW_NUMBER() OVER
                       (PARTITION BY hospitalcode, franchisecode ORDER BY MonthStart) AS HistoryOrder,
                   LAG(salesrepnamekanji) OVER
                       (PARTITION BY hospitalcode, franchisecode ORDER BY MonthStart) AS PreviousRepName
            FROM [#AccountHistoryDistinct]
        ),
        ChangedHistory AS
        (
            SELECT hospitalcode, franchisecode, header_value, MonthStart, salesrepnamekanji
            FROM SequencedHistory
            WHERE HistoryOrder = 1
               OR salesrepnamekanji <> PreviousRepName
               OR (salesrepnamekanji IS NULL AND PreviousRepName IS NOT NULL)
               OR (salesrepnamekanji IS NOT NULL AND PreviousRepName IS NULL)
        )
        -- END HISTORY_CHANGE_CTES
        INSERT INTO [#SalesHistory] (hospitalcode, franchisecode, salesrephistory)
        SELECT hospitalcode,
               franchisecode,
               STRING_AGG(
                   CONVERT(varchar(max), CONCAT(
                       header_value, ' ', CONVERT(varchar(7), MonthStart, 111), '~ ',
                       COALESCE(salesrepnamekanji, 'NULL'))),
                   CHAR(10)
               ) WITHIN GROUP (ORDER BY header_value ASC, MonthStart DESC)
        FROM ChangedHistory
        GROUP BY hospitalcode, franchisecode;

        DROP TABLE [#AccountHistoryDistinct];
        DROP TABLE [#AccountHistoryParsed];
        DROP TABLE [#AccountHistoryRaw];

        CREATE TABLE [#HistoryWide]
        (
            [hospitalcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorymip__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorywc1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorycordisc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorybwc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorycodmancnvc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        INSERT INTO [#HistoryWide]
        (
            hospitalcode,
            [jnjjapan_accountmanagerhistorymip__c],
            [jnjjapan_accountmanagerhistorywc1],
            [jnjjapan_accountmanagerhistorycordisc],
            [jnjjapan_accountmanagerhistorybwc],
            [jnjjapan_accountmanagerhistorycodmancnvc]
        )
        SELECT hospitalcode,
            MAX(CASE WHEN franchisecode = 'EEJ' THEN salesrephistory END) AS [jnjjapan_accountmanagerhistorymip__c],
            MAX(CASE WHEN franchisecode = 'ESJ' THEN salesrephistory END) AS [jnjjapan_accountmanagerhistorywc1],
            MAX(CASE WHEN franchisecode = 'EBJ' THEN salesrephistory END) AS [jnjjapan_accountmanagerhistorycordisc],
            MAX(CASE WHEN franchisecode = 'IBJ' THEN salesrephistory END) AS [jnjjapan_accountmanagerhistorybwc],
            MAX(CASE WHEN franchisecode = 'IQJ' THEN salesrephistory END) AS [jnjjapan_accountmanagerhistorycodmancnvc]
        FROM [#SalesHistory]
        GROUP BY hospitalcode;

        CREATE TABLE [#AccountCandidates]
        (
            [jnjjapan_accounttype] int NULL,
            [jnjjapan_accountcode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [accountnumber] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [name] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_officialname__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountnameabbr__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_managementbodyc] int NULL,
            [jnjjapan_integratedcivilservantflag] int NULL,
            [jnjjapan_totalbedcount__c] int NULL,
            [jnjjapan_postalcode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_state__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_city__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_street__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_representativename__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_ultfacilitysegment] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_ulthospitalcodec] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountnameult__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_officialnameultc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_postalcodeultc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_stateultc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_cityultc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_streetult__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [telephone1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [fax] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountnamekana__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_addresskana__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_status__c] int NULL,
            [jnjjapan_hospitaltype__c] int NULL,
            [jnjjapan_clinicaltraininghospital__c] bit NULL,
            [jnjjapan_specialityhospital__c] bit NULL,
            [jnjjapan_distributorname__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_headdistributorcode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_headdistributorname__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_billtodistributorcode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_billtodistributorflag] bit NULL,
            [jnjjapan_billtodistributorname__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_issapmaster] bit NULL,
            [jnjjapan_jisprefecturecode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_btbshiptocode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_mch_flag_ethicon__c] bit NULL,
            [jnjjapan_isorderblock__c] bit NULL,
            [jnjjapan_ismedicinematerial__c] bit NULL,
            [jnjjapan_ispoisonousmaterial__c] bit NULL,
            [jnjjapan_displayinportal] bit NULL,
            [jnjjapan_legacyaccountcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_btbaccountgroup] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_btbindustrycode1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_btbindustrycode2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagermip__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerenergy__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanageras__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerwc1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerwc2__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerwc3] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbwc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbio2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbio3] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercodmancns__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanageresales2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanageresales3] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerethicon1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerethicon2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanager2bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanager3bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanager4bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercnv1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercnv2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercodmancnv__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_region_energy__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibleregionbio__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_region_bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibleregioncnv__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibleregionwc__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_district_energy__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibledistrictbio__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_district_bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibledistrictcnv__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibledistrictwc__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorymip__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorywc1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorycordisc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorybwc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorycodmancnvc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);

        SET @StepName = 'BUILD_HOSPITAL';
        -- BEGIN HOSPITAL_SELECT
        INSERT INTO [#AccountCandidates]
        (
            [jnjjapan_accounttype],
            [jnjjapan_accountcode__c],
            [accountnumber],
            [name],
            [jnjjapan_officialname__c],
            [jnjjapan_accountnameabbr__c],
            [jnjjapan_managementbodyc],
            [jnjjapan_integratedcivilservantflag],
            [jnjjapan_totalbedcount__c],
            [jnjjapan_postalcode__c],
            [jnjjapan_state__c],
            [jnjjapan_city__c],
            [jnjjapan_street__c],
            [jnjjapan_representativename__c],
            [jnjjapan_ultfacilitysegment],
            [jnjjapan_ulthospitalcodec],
            [jnjjapan_accountnameult__c],
            [jnjjapan_officialnameultc],
            [jnjjapan_postalcodeultc],
            [jnjjapan_stateultc],
            [jnjjapan_cityultc],
            [jnjjapan_streetult__c],
            [telephone1],
            [fax],
            [jnjjapan_accountnamekana__c],
            [jnjjapan_addresskana__c],
            [jnjjapan_status__c],
            [jnjjapan_hospitaltype__c],
            [jnjjapan_clinicaltraininghospital__c],
            [jnjjapan_specialityhospital__c],
            [jnjjapan_distributorname__c],
            [jnjjapan_headdistributorcode__c],
            [jnjjapan_headdistributorname__c],
            [jnjjapan_billtodistributorcode__c],
            [jnjjapan_billtodistributorflag],
            [jnjjapan_billtodistributorname__c],
            [jnjjapan_issapmaster],
            [jnjjapan_jisprefecturecode__c],
            [jnjjapan_btbshiptocode__c],
            [jnjjapan_mch_flag_ethicon__c],
            [jnjjapan_isorderblock__c],
            [jnjjapan_ismedicinematerial__c],
            [jnjjapan_ispoisonousmaterial__c],
            [jnjjapan_displayinportal],
            [jnjjapan_legacyaccountcode],
            [jnjjapan_btbaccountgroup],
            [jnjjapan_btbindustrycode1],
            [jnjjapan_btbindustrycode2],
            [jnjjapan_accountmanagermip__c],
            [jnjjapan_accountmanagerenergy__c],
            [jnjjapan_accountmanageras__c],
            [jnjjapan_accountmanagerwc1],
            [jnjjapan_accountmanagerwc2__c],
            [jnjjapan_accountmanagerwc3],
            [jnjjapan_accountmanagerbwc],
            [jnjjapan_accountmanagerbio2],
            [jnjjapan_accountmanagerbio3],
            [jnjjapan_accountmanagercodmancns__c],
            [jnjjapan_accountmanageresales2],
            [jnjjapan_accountmanageresales3],
            [jnjjapan_accountmanagerethicon1],
            [jnjjapan_accountmanagerethicon2],
            [jnjjapan_accountmanagerbw__c],
            [jnjjapan_accountmanager2bw__c],
            [jnjjapan_accountmanager3bw__c],
            [jnjjapan_accountmanager4bw__c],
            [jnjjapan_accountmanagercnv1],
            [jnjjapan_accountmanagercnv2],
            [jnjjapan_accountmanagercodmancnv__c],
            [jnjjapan_responsible_region_energy__c],
            [jnjjapan_responsibleregionbio__c],
            [jnjjapan_responsible_region_bw__c],
            [jnjjapan_responsibleregioncnv__c],
            [jnjjapan_responsibleregionwc__c],
            [jnjjapan_responsible_district_energy__c],
            [jnjjapan_responsibledistrictbio__c],
            [jnjjapan_responsible_district_bw__c],
            [jnjjapan_responsibledistrictcnv__c],
            [jnjjapan_responsibledistrictwc__c],
            [jnjjapan_accountmanagerhistorymip__c],
            [jnjjapan_accountmanagerhistorywc1],
            [jnjjapan_accountmanagerhistorycordisc],
            [jnjjapan_accountmanagerhistorybwc],
            [jnjjapan_accountmanagerhistorycodmancnvc]
        )
        SELECT
            CONVERT(int, (CASE h.facilitycoderecordid WHEN '00' THEN 100000002 WHEN '04' THEN 731840000 ELSE 100000004 END)) AS [jnjjapan_accounttype],
            CONVERT(varchar(max), (h.hospitalcode) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountcode__c],
            CONVERT(varchar(max), (h.hospitalcode) COLLATE Latin1_General_100_BIN2_UTF8) AS [accountnumber],
            CONVERT(varchar(max), (CASE WHEN h.recordstatuscode NOT IN ('D','H') THEN TRIM(h.abbreviatedfacilitynamekanji) ELSE N'【使用不可】' + CONVERT(nvarchar(max), TRIM(h.abbreviatedfacilitynamekanji)) END) COLLATE Latin1_General_100_BIN2_UTF8) AS [name],
            CONVERT(varchar(max), (TRIM(h.officialfacilitynamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_officialname__c],
            CONVERT(varchar(max), (TRIM(h.abbreviatedfacilitynamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountnameabbr__c],
            CONVERT(int, (mb.[NAME_ID])) AS [jnjjapan_managementbodyc],
            CONVERT(int, (mb.[KBN_ID])) AS [jnjjapan_integratedcivilservantflag],
            CONVERT(int, (h.bedcountcapacity)) AS [jnjjapan_totalbedcount__c],
            CONVERT(varchar(max), (CASE WHEN LEN(a.PostalDigits) = 7 THEN LEFT(a.PostalDigits, 3) + '-' + SUBSTRING(a.PostalDigits, 4, 4) ELSE a.PostalDigits END) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_postalcode__c],
            CONVERT(varchar(max), (a.StateName) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_state__c],
            CONVERT(varchar(max), (a.CityName) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_city__c],
            CONVERT(varchar(max), (TRIM(SUBSTRING(CONVERT(varchar(max), h.addresskanji), COALESCE(LEN(a.StateName) + LEN(a.CityName), 0) + 1, 2147483647))) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_street__c],
            CONVERT(varchar(max), (TRIM(h.representativenamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_representativename__c],
            CONVERT(varchar(max), (l.namekanji) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_ultfacilitysegment],
            CONVERT(varchar(max), (TRIM(h.ulthospitalcode)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_ulthospitalcodec],
            CONVERT(varchar(max), (CASE WHEN h.recordstatuscode NOT IN ('D','H') THEN TRIM(h.abbreviatedfacilitynamekanji) ELSE N'【使用不可】' + CONVERT(nvarchar(max), TRIM(h.abbreviatedfacilitynamekanji)) END) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountnameult__c],
            CONVERT(varchar(max), (TRIM(h.officialfacilitynamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_officialnameultc],
            CONVERT(varchar(max), (CASE WHEN LEN(a.PostalDigits) = 7 THEN LEFT(a.PostalDigits, 3) + '-' + SUBSTRING(a.PostalDigits, 4, 4) ELSE a.PostalDigits END) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_postalcodeultc],
            CONVERT(varchar(max), (a.StateName) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_stateultc],
            CONVERT(varchar(max), (a.CityName) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_cityultc],
            CONVERT(varchar(max), (TRIM(SUBSTRING(CONVERT(varchar(max), h.addresskanji), COALESCE(LEN(a.StateName) + LEN(a.CityName), 0) + 1, 2147483647))) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_streetult__c],
            CONVERT(varchar(max), (h.telephonenumber) COLLATE Latin1_General_100_BIN2_UTF8) AS [telephone1],
            CAST(NULL AS varchar(max)) AS [fax],
            CONVERT(varchar(max), (TRIM(h.officialfacilitynamekana)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountnamekana__c],
            CONVERT(varchar(max), (TRIM(h.addresskana)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_addresskana__c],
            CONVERT(int, (CASE WHEN h.recordstatuscode NOT IN ('D','H') THEN 0 ELSE 1 END)) AS [jnjjapan_status__c],
            CONVERT(int, (CASE h.hospitaltype WHEN 1 THEN 731840002 WHEN 2 THEN 731840003 WHEN 3 THEN 731840004 WHEN 4 THEN 731840005 WHEN 5 THEN 731840006 WHEN 6 THEN 731840007 WHEN 7 THEN 731840008 WHEN 9 THEN 731840009 ELSE NULL END)) AS [jnjjapan_hospitaltype__c],
            CONVERT(bit, (CASE WHEN f.clinicaltrainingcorehospital1flag = 1 OR f.clinicaltrainingcorehospital2groupflag = 1 OR f.clinicaltraininghospitaltypegroupflag = 1 THEN 1 ELSE 0 END)) AS [jnjjapan_clinicaltraininghospital__c],
            CONVERT(bit, (CASE WHEN f.advancetreatmenthospitalflag = 1 THEN 1 ELSE 0 END)) AS [jnjjapan_specialityhospital__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_distributorname__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_headdistributorcode__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_headdistributorname__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_billtodistributorcode__c],
            CAST(NULL AS bit) AS [jnjjapan_billtodistributorflag],
            CAST(NULL AS varchar(max)) AS [jnjjapan_billtodistributorname__c],
            CONVERT(bit, (CASE WHEN LEFT(h.hospitalcode, 3) <> 'LEG' THEN 1 ELSE 0 END)) AS [jnjjapan_issapmaster],
            CONVERT(varchar(max), (h.prefecturecode) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_jisprefecturecode__c],
            CONVERT(varchar(max), (st.btbshiptocode) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_btbshiptocode__c],
            CONVERT(bit, (COALESCE(mch.mch_flag_ethicon, 0))) AS [jnjjapan_mch_flag_ethicon__c],
            CAST(NULL AS bit) AS [jnjjapan_isorderblock__c],
            CAST(NULL AS bit) AS [jnjjapan_ismedicinematerial__c],
            CAST(NULL AS bit) AS [jnjjapan_ispoisonousmaterial__c],
            CONVERT(bit, (CASE WHEN h.facilitycoderecordid = '00' AND h.recordstatuscode NOT IN ('D','H') THEN 1 ELSE 0 END)) AS [jnjjapan_displayinportal],
            CONVERT(varchar(max), (h.sishospitalcode) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_legacyaccountcode],
            CONVERT(varchar(max), ('ZIND') COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_btbaccountgroup],
            CONVERT(varchar(max), ('0700') COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_btbindustrycode1],
            CONVERT(varchar(max), ('1000') COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_btbindustrycode2],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagermip__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagermip__c],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagerenergy__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerenergy__c],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanageras__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanageras__c],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagerwc1]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerwc1],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagerwc2__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerwc2__c],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagerwc3]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerwc3],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagerbwc]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerbwc],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagerbio2]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerbio2],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagerbio3]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerbio3],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagercodmancns__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagercodmancns__c],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanageresales2]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanageresales2],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanageresales3]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanageresales3],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagerethicon1]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerethicon1],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagerethicon2]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerethicon2],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagerbw__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerbw__c],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanager2bw__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanager2bw__c],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanager3bw__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanager3bw__c],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanager4bw__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanager4bw__c],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagercnv1]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagercnv1],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagercnv2]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagercnv2],
            CONVERT(varchar(max), (r.[jnjjapan_accountmanagercodmancnv__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagercodmancnv__c],
            CONVERT(varchar(max), (r.[jnjjapan_responsible_region_energy__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_responsible_region_energy__c],
            CONVERT(varchar(max), (r.[jnjjapan_responsibleregionbio__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_responsibleregionbio__c],
            CONVERT(varchar(max), (r.[jnjjapan_responsible_region_bw__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_responsible_region_bw__c],
            CONVERT(varchar(max), (r.[jnjjapan_responsibleregioncnv__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_responsibleregioncnv__c],
            CONVERT(varchar(max), (r.[jnjjapan_responsibleregionwc__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_responsibleregionwc__c],
            CONVERT(varchar(max), (r.[jnjjapan_responsible_district_energy__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_responsible_district_energy__c],
            CONVERT(varchar(max), (r.[jnjjapan_responsibledistrictbio__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_responsibledistrictbio__c],
            CONVERT(varchar(max), (r.[jnjjapan_responsible_district_bw__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_responsible_district_bw__c],
            CONVERT(varchar(max), (r.[jnjjapan_responsibledistrictcnv__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_responsibledistrictcnv__c],
            CONVERT(varchar(max), (r.[jnjjapan_responsibledistrictwc__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_responsibledistrictwc__c],
            CONVERT(varchar(max), (hist.[jnjjapan_accountmanagerhistorymip__c]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerhistorymip__c],
            CONVERT(varchar(max), (hist.[jnjjapan_accountmanagerhistorywc1]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerhistorywc1],
            CONVERT(varchar(max), (hist.[jnjjapan_accountmanagerhistorycordisc]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerhistorycordisc],
            CONVERT(varchar(max), (hist.[jnjjapan_accountmanagerhistorybwc]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerhistorybwc],
            CONVERT(varchar(max), (hist.[jnjjapan_accountmanagerhistorycodmancnvc]) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountmanagerhistorycodmancnvc]
        FROM [InputLakehouse].[dbo].[jp_dw_hospital_all_dim] AS h
        LEFT JOIN [InputLakehouse].[dbo].[jp_dw_codelist_ult_dim] AS l
            ON h.facilitysegment = l.code AND l.layouttypedimsid = 10
        LEFT JOIN [dbo].[T_MANAGED_BODY_CNV] AS mb
            ON CONVERT(varchar(max), h.managementbody) COLLATE Latin1_General_100_BIN2_UTF8 = CONVERT(varchar(max), mb.[CODE])
        LEFT JOIN [InputLakehouse].[dbo].[jp_dw_facilityaddinfo_ult_dim] AS f
            ON h.sishospitalcode = f.jjmhospitalcode
        LEFT JOIN [#Mch] AS mch
            ON h.hospitalcode COLLATE Latin1_General_100_BIN2_UTF8 = mch.hospitalcode
        LEFT JOIN [#ShipTo] AS st
            ON h.hospitalcode COLLATE Latin1_General_100_BIN2_UTF8 = st.hospitalcode
        LEFT JOIN [#Postcode1] AS p1
            ON (CONVERT(varchar(max), h.prefecturecode) + CONVERT(varchar(max), h.citywardtownvillagecode)) COLLATE Latin1_General_100_BIN2_UTF8 = p1.nationwidemunicipalgovernmentcode
        LEFT JOIN [#Postcode2] AS p2
            ON REPLACE(TRIM(CONVERT(varchar(max), h.addresspostcode)), '-', '') COLLATE Latin1_General_100_BIN2_UTF8 = p2.postcode7digits
        LEFT JOIN [#RepWide] AS r
            ON h.hospitalcode COLLATE Latin1_General_100_BIN2_UTF8 = r.hospitalcode
        LEFT JOIN [#HistoryWide] AS hist
            ON h.hospitalcode COLLATE Latin1_General_100_BIN2_UTF8 = hist.hospitalcode
        CROSS APPLY
        (
            SELECT TRIM(COALESCE(p1.prefecturenamekanji, p2.prefecturenamekanji)) AS StateName,
                   TRIM(COALESCE(p1.citywardtownvillagenamekanji, p2.citywardtownvillagenamekanji)) AS CityName,
                   REPLACE(TRIM(CONVERT(varchar(max), h.addresspostcode)), '-', '') AS PostalDigits
        ) AS a
        WHERE h.hospitalcode IS NOT NULL
          AND h.facilitycoderecordid <> '03';

        -- END HOSPITAL_SELECT
        SELECT @HospitalRows = COUNT_BIG(*) FROM [#AccountCandidates];

        SET @StepName = 'APPLY_HOSPITAL_EXCEPTIONS';
        -- T_DWHIF_ACCOUNT例外処理!A5:D11
        UPDATE [#AccountCandidates]
        SET jnjjapan_accounttype = 100000002,
            jnjjapan_hospitaltype__c = 731840002,
            jnjjapan_totalbedcount__c = 736,
            jnjjapan_representativename__c = N'木下　芳一',
            jnjjapan_managementbodyc = 731840016,
            jnjjapan_integratedcivilservantflag = 731840000
        WHERE jnjjapan_accountcode__c = '0012626946';

        -- T_DWHIF_ACCOUNT例外処理!A15:C20。指定された5列だけを上書きする。
        UPDATE [#AccountCandidates]
        SET [name] = N'姫路循環器病センター　県立',
            jnjjapan_officialname__c = N'姫路循環器病センター　県立',
            jnjjapan_accountnameabbr__c = N'姫路循環器病センター　県立',
            jnjjapan_accountnameult__c = N'姫路循環器病センター　県立',
            jnjjapan_officialnameultc = N'姫路循環器病センター　県立'
        WHERE jnjjapan_accountcode__c = '0012081554';

        SET @StepName = 'BUILD_DISTRIBUTOR';
        -- BEGIN DISTRIBUTOR_SELECT
        INSERT INTO [#AccountCandidates]
        (
            [jnjjapan_accounttype],
            [jnjjapan_accountcode__c],
            [accountnumber],
            [name],
            [jnjjapan_officialname__c],
            [jnjjapan_accountnameabbr__c],
            [jnjjapan_managementbodyc],
            [jnjjapan_integratedcivilservantflag],
            [jnjjapan_totalbedcount__c],
            [jnjjapan_postalcode__c],
            [jnjjapan_state__c],
            [jnjjapan_city__c],
            [jnjjapan_street__c],
            [jnjjapan_representativename__c],
            [jnjjapan_ultfacilitysegment],
            [jnjjapan_ulthospitalcodec],
            [jnjjapan_accountnameult__c],
            [jnjjapan_officialnameultc],
            [jnjjapan_postalcodeultc],
            [jnjjapan_stateultc],
            [jnjjapan_cityultc],
            [jnjjapan_streetult__c],
            [telephone1],
            [fax],
            [jnjjapan_accountnamekana__c],
            [jnjjapan_addresskana__c],
            [jnjjapan_status__c],
            [jnjjapan_hospitaltype__c],
            [jnjjapan_clinicaltraininghospital__c],
            [jnjjapan_specialityhospital__c],
            [jnjjapan_distributorname__c],
            [jnjjapan_headdistributorcode__c],
            [jnjjapan_headdistributorname__c],
            [jnjjapan_billtodistributorcode__c],
            [jnjjapan_billtodistributorflag],
            [jnjjapan_billtodistributorname__c],
            [jnjjapan_issapmaster],
            [jnjjapan_jisprefecturecode__c],
            [jnjjapan_btbshiptocode__c],
            [jnjjapan_mch_flag_ethicon__c],
            [jnjjapan_isorderblock__c],
            [jnjjapan_ismedicinematerial__c],
            [jnjjapan_ispoisonousmaterial__c],
            [jnjjapan_displayinportal],
            [jnjjapan_legacyaccountcode],
            [jnjjapan_btbaccountgroup],
            [jnjjapan_btbindustrycode1],
            [jnjjapan_btbindustrycode2],
            [jnjjapan_accountmanagermip__c],
            [jnjjapan_accountmanagerenergy__c],
            [jnjjapan_accountmanageras__c],
            [jnjjapan_accountmanagerwc1],
            [jnjjapan_accountmanagerwc2__c],
            [jnjjapan_accountmanagerwc3],
            [jnjjapan_accountmanagerbwc],
            [jnjjapan_accountmanagerbio2],
            [jnjjapan_accountmanagerbio3],
            [jnjjapan_accountmanagercodmancns__c],
            [jnjjapan_accountmanageresales2],
            [jnjjapan_accountmanageresales3],
            [jnjjapan_accountmanagerethicon1],
            [jnjjapan_accountmanagerethicon2],
            [jnjjapan_accountmanagerbw__c],
            [jnjjapan_accountmanager2bw__c],
            [jnjjapan_accountmanager3bw__c],
            [jnjjapan_accountmanager4bw__c],
            [jnjjapan_accountmanagercnv1],
            [jnjjapan_accountmanagercnv2],
            [jnjjapan_accountmanagercodmancnv__c],
            [jnjjapan_responsible_region_energy__c],
            [jnjjapan_responsibleregionbio__c],
            [jnjjapan_responsible_region_bw__c],
            [jnjjapan_responsibleregioncnv__c],
            [jnjjapan_responsibleregionwc__c],
            [jnjjapan_responsible_district_energy__c],
            [jnjjapan_responsibledistrictbio__c],
            [jnjjapan_responsible_district_bw__c],
            [jnjjapan_responsibledistrictcnv__c],
            [jnjjapan_responsibledistrictwc__c],
            [jnjjapan_accountmanagerhistorymip__c],
            [jnjjapan_accountmanagerhistorywc1],
            [jnjjapan_accountmanagerhistorycordisc],
            [jnjjapan_accountmanagerhistorybwc],
            [jnjjapan_accountmanagerhistorycodmancnvc]
        )
        SELECT
            CONVERT(int, (731840002)) AS [jnjjapan_accounttype],
            CONVERT(varchar(max), (d.distributorcode) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountcode__c],
            CONVERT(varchar(max), (d.distributorcode) COLLATE Latin1_General_100_BIN2_UTF8) AS [accountnumber],
            CONVERT(varchar(max), (CASE WHEN d.statusflag = 0 THEN TRIM(d.distributornameabbreviationkanji) ELSE N'【使用不可】' + CONVERT(nvarchar(max), TRIM(d.distributornameabbreviationkanji)) END) COLLATE Latin1_General_100_BIN2_UTF8) AS [name],
            CONVERT(varchar(max), (TRIM(d.distributornamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_officialname__c],
            CONVERT(varchar(max), (TRIM(d.distributornameabbreviationkanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountnameabbr__c],
            CAST(NULL AS int) AS [jnjjapan_managementbodyc],
            CAST(NULL AS int) AS [jnjjapan_integratedcivilservantflag],
            CAST(NULL AS int) AS [jnjjapan_totalbedcount__c],
            CONVERT(varchar(max), (CASE WHEN LEN(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', '')) = 7 THEN LEFT(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', ''), 3) + '-' + SUBSTRING(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', ''), 4, 4) ELSE REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', '') END) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_postalcode__c],
            CONVERT(varchar(max), (TRIM(p.prefecturecodenamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_state__c],
            CONVERT(varchar(max), (TRIM(d.citywardtownvillagename)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_city__c],
            CONVERT(varchar(max), (TRIM(CONVERT(varchar(max), d.localcommunitynamehousenumberkanji) + CONVERT(varchar(max), d.otherbuildingnamekanji))) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_street__c],
            CAST(NULL AS varchar(100)) AS [jnjjapan_representativename__c],
            CAST(NULL AS varchar(255)) AS [jnjjapan_ultfacilitysegment],
            CAST(NULL AS varchar(20)) AS [jnjjapan_ulthospitalcodec],
            CONVERT(varchar(max), (CASE WHEN d.statusflag = 0 THEN TRIM(d.distributornameabbreviationkanji) ELSE N'【使用不可】' + CONVERT(nvarchar(max), TRIM(d.distributornameabbreviationkanji)) END) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountnameult__c],
            CONVERT(varchar(max), (TRIM(d.distributornamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_officialnameultc],
            CONVERT(varchar(max), (TRIM(CASE WHEN LEN(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', '')) = 7 THEN LEFT(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', ''), 3) + '-' + SUBSTRING(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', ''), 4, 4) ELSE REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', '') END)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_postalcodeultc],
            CONVERT(varchar(max), (TRIM(p.prefecturecodenamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_stateultc],
            CONVERT(varchar(max), (TRIM(d.citywardtownvillagename)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_cityultc],
            CONVERT(varchar(max), (TRIM(CONVERT(varchar(max), d.localcommunitynamehousenumberkanji) + CONVERT(varchar(max), d.otherbuildingnamekanji))) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_streetult__c],
            CONVERT(varchar(max), (TRIM(d.distributortelephonenumber1)) COLLATE Latin1_General_100_BIN2_UTF8) AS [telephone1],
            CONVERT(varchar(max), (TRIM(d.distributorfaxnumber)) COLLATE Latin1_General_100_BIN2_UTF8) AS [fax],
            CONVERT(varchar(max), (TRIM(d.distributornamekana)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountnamekana__c],
            CAST(NULL AS varchar(255)) AS [jnjjapan_addresskana__c],
            CONVERT(int, (d.statusflag)) AS [jnjjapan_status__c],
            CAST(NULL AS int) AS [jnjjapan_hospitaltype__c],
            CAST(NULL AS bit) AS [jnjjapan_clinicaltraininghospital__c],
            CAST(NULL AS bit) AS [jnjjapan_specialityhospital__c],
            CONVERT(varchar(max), (TRIM(hd.distributornamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_distributorname__c],
            CONVERT(varchar(max), (d.headdistributorcode) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_headdistributorcode__c],
            CONVERT(varchar(max), (TRIM(d.headdistributornamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_headdistributorname__c],
            CONVERT(varchar(max), (bt.billtodistributorcode) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_billtodistributorcode__c],
            CONVERT(bit, (bt.billtodistributorflag)) AS [jnjjapan_billtodistributorflag],
            CONVERT(varchar(max), (TRIM(bt.billtodistributorname)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_billtodistributorname__c],
            CONVERT(bit, (CASE WHEN d.legacyflag = 0 THEN 1 ELSE 0 END)) AS [jnjjapan_issapmaster],
            CAST(NULL AS varchar(100)) AS [jnjjapan_jisprefecturecode__c],
            CAST(NULL AS varchar(20)) AS [jnjjapan_btbshiptocode__c],
            CAST(NULL AS bit) AS [jnjjapan_mch_flag_ethicon__c],
            CONVERT(bit, (CASE WHEN LEN(cm.kna1_aufsd) <> 0 THEN 1 ELSE 0 END)) AS [jnjjapan_isorderblock__c],
            CONVERT(bit, (CASE WHEN med.distributorcode IS NOT NULL THEN 1 ELSE 0 END)) AS [jnjjapan_ismedicinematerial__c],
            CONVERT(bit, (CASE WHEN poi.distributorcode IS NOT NULL THEN 1 ELSE 0 END)) AS [jnjjapan_ispoisonousmaterial__c],
            CONVERT(bit, (0)) AS [jnjjapan_displayinportal],
            CONVERT(varchar(max), (TRIM(d.legacycode)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_legacyaccountcode],
            CONVERT(varchar(max), (TRIM(d.accountgroup)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_btbaccountgroup],
            CONVERT(varchar(max), (TRIM(cm.kna1_bran1)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_btbindustrycode1],
            CONVERT(varchar(max), (TRIM(cm.kna1_bran2)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_btbindustrycode2],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagermip__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerenergy__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanageras__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerwc1],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerwc2__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerwc3],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerbwc],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerbio2],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerbio3],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagercodmancns__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanageresales2],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanageresales3],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerethicon1],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerethicon2],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerbw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanager2bw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanager3bw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanager4bw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagercnv1],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagercnv2],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagercodmancnv__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsible_region_energy__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibleregionbio__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsible_region_bw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibleregioncnv__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibleregionwc__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsible_district_energy__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibledistrictbio__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsible_district_bw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibledistrictcnv__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibledistrictwc__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerhistorymip__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerhistorywc1],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerhistorycordisc],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerhistorybwc],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerhistorycodmancnvc]
        FROM [InputLakehouse].[dbo].[jp_dw_distributor_dim] AS d
        INNER JOIN [InputLakehouse].[dbo].[jp_dw_btb_customermain] AS cm
            ON d.distributorcode = cm.kna1_kunnr
        LEFT JOIN [InputLakehouse].[dbo].[jp_dw_prefecture_ult_dim] AS p
            ON d.jisprefecturecode = p.jisprefecturecode
        LEFT JOIN [InputLakehouse].[dbo].[jp_dw_headdistributor_mms_dim] AS hd
            ON d.distributorcode = hd.distributorcode
        LEFT JOIN [#BillTo] AS bt ON d.distributorcode COLLATE Latin1_General_100_BIN2_UTF8 = bt.distributorcode
        LEFT JOIN [#Medicine] AS med ON d.distributorcode COLLATE Latin1_General_100_BIN2_UTF8 = med.distributorcode
        LEFT JOIN [#Poison] AS poi ON d.distributorcode COLLATE Latin1_General_100_BIN2_UTF8 = poi.distributorcode
        WHERE d.distributorcode NOT IN ('0012400070', '0012400071', '0012400072')
          AND d.distributorcode NOT IN ('0012007793', '0012394492', '0012400228')
          AND d.distributornameabbreviationkanji NOT LIKE 'CHJ%'
          AND d.distributornameabbreviationkanji NOT LIKE 'LFS%'
          AND d.distributornameabbreviationkanji NOT LIKE 'IART%'
          AND d.distributornameabbreviationkanji NOT LIKE N'[[]削除]IART%'
          AND d.distributornameabbreviationkanji NOT LIKE N'%入金消込%'
          AND (
            (d.accountgroup = 'Z005' AND cm.kna1_bran1 = '1500' AND cm.kna1_bran2 = '2000')
            OR     (d.accountgroup = 'Z006' AND cm.kna1_bran1 = '1500' AND cm.kna1_bran2 = '2000')
            OR     (d.accountgroup = 'Z006' AND cm.kna1_bran1 = '1500' AND cm.kna1_bran2 = '2899')
            OR     (d.accountgroup = 'Z006' AND cm.kna1_bran1 = '0200' AND cm.kna1_bran2 = '0230')
            OR     (d.accountgroup = 'Z005' AND cm.kna1_bran1 = '1500' AND cm.kna1_bran2 = '1145')
            OR     (d.accountgroup = 'Z005' AND cm.kna1_bran1 = '0200' AND cm.kna1_bran2 = '0230')
            OR     (d.accountgroup = 'Z006' AND cm.kna1_bran1 = '1500' AND cm.kna1_bran2 = '2417')
            OR     (d.accountgroup = 'Z005' AND cm.kna1_bran1 = '1700' AND cm.kna1_bran2 = '6700')
            OR     (d.accountgroup = 'Z008' AND cm.kna1_bran1 = '1500' AND cm.kna1_bran2 = '2899')
          )
          AND d.distributorcode COLLATE Latin1_General_100_BIN2_UTF8 NOT IN (SELECT CustomerNumber FROM [dbo].[T_Amberjack_CodeList]);

        -- END DISTRIBUTOR_SELECT
        SELECT @DistributorRows = COUNT_BIG(*) - @HospitalRows FROM [#AccountCandidates];

        SET @StepName = 'BUILD_JJ_BRANCH';
        -- BEGIN JJ_BRANCH_SELECT
        INSERT INTO [#AccountCandidates]
        (
            [jnjjapan_accounttype],
            [jnjjapan_accountcode__c],
            [accountnumber],
            [name],
            [jnjjapan_officialname__c],
            [jnjjapan_accountnameabbr__c],
            [jnjjapan_managementbodyc],
            [jnjjapan_integratedcivilservantflag],
            [jnjjapan_totalbedcount__c],
            [jnjjapan_postalcode__c],
            [jnjjapan_state__c],
            [jnjjapan_city__c],
            [jnjjapan_street__c],
            [jnjjapan_representativename__c],
            [jnjjapan_ultfacilitysegment],
            [jnjjapan_ulthospitalcodec],
            [jnjjapan_accountnameult__c],
            [jnjjapan_officialnameultc],
            [jnjjapan_postalcodeultc],
            [jnjjapan_stateultc],
            [jnjjapan_cityultc],
            [jnjjapan_streetult__c],
            [telephone1],
            [fax],
            [jnjjapan_accountnamekana__c],
            [jnjjapan_addresskana__c],
            [jnjjapan_status__c],
            [jnjjapan_hospitaltype__c],
            [jnjjapan_clinicaltraininghospital__c],
            [jnjjapan_specialityhospital__c],
            [jnjjapan_distributorname__c],
            [jnjjapan_headdistributorcode__c],
            [jnjjapan_headdistributorname__c],
            [jnjjapan_billtodistributorcode__c],
            [jnjjapan_billtodistributorflag],
            [jnjjapan_billtodistributorname__c],
            [jnjjapan_issapmaster],
            [jnjjapan_jisprefecturecode__c],
            [jnjjapan_btbshiptocode__c],
            [jnjjapan_mch_flag_ethicon__c],
            [jnjjapan_isorderblock__c],
            [jnjjapan_ismedicinematerial__c],
            [jnjjapan_ispoisonousmaterial__c],
            [jnjjapan_displayinportal],
            [jnjjapan_legacyaccountcode],
            [jnjjapan_btbaccountgroup],
            [jnjjapan_btbindustrycode1],
            [jnjjapan_btbindustrycode2],
            [jnjjapan_accountmanagermip__c],
            [jnjjapan_accountmanagerenergy__c],
            [jnjjapan_accountmanageras__c],
            [jnjjapan_accountmanagerwc1],
            [jnjjapan_accountmanagerwc2__c],
            [jnjjapan_accountmanagerwc3],
            [jnjjapan_accountmanagerbwc],
            [jnjjapan_accountmanagerbio2],
            [jnjjapan_accountmanagerbio3],
            [jnjjapan_accountmanagercodmancns__c],
            [jnjjapan_accountmanageresales2],
            [jnjjapan_accountmanageresales3],
            [jnjjapan_accountmanagerethicon1],
            [jnjjapan_accountmanagerethicon2],
            [jnjjapan_accountmanagerbw__c],
            [jnjjapan_accountmanager2bw__c],
            [jnjjapan_accountmanager3bw__c],
            [jnjjapan_accountmanager4bw__c],
            [jnjjapan_accountmanagercnv1],
            [jnjjapan_accountmanagercnv2],
            [jnjjapan_accountmanagercodmancnv__c],
            [jnjjapan_responsible_region_energy__c],
            [jnjjapan_responsibleregionbio__c],
            [jnjjapan_responsible_region_bw__c],
            [jnjjapan_responsibleregioncnv__c],
            [jnjjapan_responsibleregionwc__c],
            [jnjjapan_responsible_district_energy__c],
            [jnjjapan_responsibledistrictbio__c],
            [jnjjapan_responsible_district_bw__c],
            [jnjjapan_responsibledistrictcnv__c],
            [jnjjapan_responsibledistrictwc__c],
            [jnjjapan_accountmanagerhistorymip__c],
            [jnjjapan_accountmanagerhistorywc1],
            [jnjjapan_accountmanagerhistorycordisc],
            [jnjjapan_accountmanagerhistorybwc],
            [jnjjapan_accountmanagerhistorycodmancnvc]
        )
        SELECT
            CONVERT(int, (731840004)) AS [jnjjapan_accounttype],
            CONVERT(varchar(max), (d.distributorcode) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountcode__c],
            CONVERT(varchar(max), (d.distributorcode) COLLATE Latin1_General_100_BIN2_UTF8) AS [accountnumber],
            CONVERT(varchar(max), (CASE WHEN d.statusflag = 0 THEN TRIM(COALESCE(jb.accountnameabbr COLLATE Latin1_General_100_BIN2_UTF8, d.distributornameabbreviationkanji)) ELSE N'【使用不可】' + CONVERT(nvarchar(max), TRIM(COALESCE(jb.accountnameabbr COLLATE Latin1_General_100_BIN2_UTF8, d.distributornameabbreviationkanji))) END) COLLATE Latin1_General_100_BIN2_UTF8) AS [name],
            CONVERT(varchar(max), (TRIM(d.distributornamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_officialname__c],
            CONVERT(varchar(max), (TRIM(COALESCE(jb.accountnameabbr COLLATE Latin1_General_100_BIN2_UTF8, d.distributornameabbreviationkanji))) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountnameabbr__c],
            CAST(NULL AS int) AS [jnjjapan_managementbodyc],
            CAST(NULL AS int) AS [jnjjapan_integratedcivilservantflag],
            CAST(NULL AS int) AS [jnjjapan_totalbedcount__c],
            CONVERT(varchar(max), (CASE WHEN LEN(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', '')) = 7 THEN LEFT(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', ''), 3) + '-' + SUBSTRING(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', ''), 4, 4) ELSE REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', '') END) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_postalcode__c],
            CONVERT(varchar(max), (p.prefecturecodenamekanji) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_state__c],
            CONVERT(varchar(max), (TRIM(d.citywardtownvillagename)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_city__c],
            CONVERT(varchar(max), (TRIM(CONVERT(varchar(max), d.localcommunitynamehousenumberkanji) + CONVERT(varchar(max), d.otherbuildingnamekanji))) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_street__c],
            CAST(NULL AS varchar(100)) AS [jnjjapan_representativename__c],
            CAST(NULL AS varchar(255)) AS [jnjjapan_ultfacilitysegment],
            CAST(NULL AS varchar(20)) AS [jnjjapan_ulthospitalcodec],
            CONVERT(varchar(max), (CASE WHEN d.statusflag = 0 THEN TRIM(COALESCE(jb.accountnameabbr COLLATE Latin1_General_100_BIN2_UTF8, d.distributornameabbreviationkanji)) ELSE N'【使用不可】' + CONVERT(nvarchar(max), TRIM(COALESCE(jb.accountnameabbr COLLATE Latin1_General_100_BIN2_UTF8, d.distributornameabbreviationkanji))) END) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountnameult__c],
            CONVERT(varchar(max), (TRIM(d.distributornamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_officialnameultc],
            CONVERT(varchar(max), (TRIM(CASE WHEN LEN(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', '')) = 7 THEN LEFT(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', ''), 3) + '-' + SUBSTRING(REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', ''), 4, 4) ELSE REPLACE(TRIM(CONVERT(varchar(max), d.distributorpostcode)), '-', '') END)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_postalcodeultc],
            CONVERT(varchar(max), (TRIM(p.prefecturecodenamekanji)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_stateultc],
            CONVERT(varchar(max), (TRIM(d.citywardtownvillagename)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_cityultc],
            CONVERT(varchar(max), (TRIM(CONVERT(varchar(max), d.localcommunitynamehousenumberkanji) + CONVERT(varchar(max), d.otherbuildingnamekanji))) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_streetult__c],
            CONVERT(varchar(max), (d.distributortelephonenumber1) COLLATE Latin1_General_100_BIN2_UTF8) AS [telephone1],
            CONVERT(varchar(max), (d.distributorfaxnumber) COLLATE Latin1_General_100_BIN2_UTF8) AS [fax],
            CONVERT(varchar(max), (TRIM(d.distributornamekana)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_accountnamekana__c],
            CAST(NULL AS varchar(255)) AS [jnjjapan_addresskana__c],
            CONVERT(int, (d.statusflag)) AS [jnjjapan_status__c],
            CAST(NULL AS int) AS [jnjjapan_hospitaltype__c],
            CAST(NULL AS bit) AS [jnjjapan_clinicaltraininghospital__c],
            CAST(NULL AS bit) AS [jnjjapan_specialityhospital__c],
            CAST(NULL AS varchar(255)) AS [jnjjapan_distributorname__c],
            CAST(NULL AS varchar(255)) AS [jnjjapan_headdistributorcode__c],
            CAST(NULL AS varchar(255)) AS [jnjjapan_headdistributorname__c],
            CAST(NULL AS varchar(255)) AS [jnjjapan_billtodistributorcode__c],
            CAST(NULL AS bit) AS [jnjjapan_billtodistributorflag],
            CAST(NULL AS varchar(255)) AS [jnjjapan_billtodistributorname__c],
            CONVERT(bit, (CASE WHEN d.legacyflag = 0 THEN 1 ELSE 0 END)) AS [jnjjapan_issapmaster],
            CAST(NULL AS varchar(100)) AS [jnjjapan_jisprefecturecode__c],
            CAST(NULL AS varchar(20)) AS [jnjjapan_btbshiptocode__c],
            CAST(NULL AS bit) AS [jnjjapan_mch_flag_ethicon__c],
            CAST(NULL AS bit) AS [jnjjapan_isorderblock__c],
            CAST(NULL AS bit) AS [jnjjapan_ismedicinematerial__c],
            CAST(NULL AS bit) AS [jnjjapan_ispoisonousmaterial__c],
            CONVERT(bit, (0)) AS [jnjjapan_displayinportal],
            CONVERT(varchar(max), (TRIM(d.legacycode)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_legacyaccountcode],
            CONVERT(varchar(max), (TRIM(d.accountgroup)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_btbaccountgroup],
            CONVERT(varchar(max), (TRIM(cm.kna1_bran1)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_btbindustrycode1],
            CONVERT(varchar(max), (TRIM(cm.kna1_bran2)) COLLATE Latin1_General_100_BIN2_UTF8) AS [jnjjapan_btbindustrycode2],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagermip__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerenergy__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanageras__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerwc1],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerwc2__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerwc3],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerbwc],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerbio2],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerbio3],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagercodmancns__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanageresales2],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanageresales3],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerethicon1],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerethicon2],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerbw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanager2bw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanager3bw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanager4bw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagercnv1],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagercnv2],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagercodmancnv__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsible_region_energy__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibleregionbio__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsible_region_bw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibleregioncnv__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibleregionwc__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsible_district_energy__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibledistrictbio__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsible_district_bw__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibledistrictcnv__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_responsibledistrictwc__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerhistorymip__c],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerhistorywc1],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerhistorycordisc],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerhistorybwc],
            CAST(NULL AS varchar(max)) AS [jnjjapan_accountmanagerhistorycodmancnvc]
        FROM [InputLakehouse].[dbo].[jp_dw_distributor_dim] AS d
        INNER JOIN [InputLakehouse].[dbo].[jp_dw_btb_customermain] AS cm
            ON d.distributorcode = cm.kna1_kunnr
        LEFT JOIN [InputLakehouse].[dbo].[jp_dw_prefecture_ult_dim] AS p
            ON d.jisprefecturecode = p.jisprefecturecode
        LEFT JOIN [dbo].[T_JJBranch_accountnameabbr] AS jb
            ON d.distributorcode COLLATE Latin1_General_100_BIN2_UTF8 = jb.distributorcode
        WHERE d.distributorcode IN (
            '0012140312', '0012140473', '0012400068', '0012400069', '0012498754', '0012553435', '0012609300', '0012650932', '0012650933', '0012650920', '0012650931', '0012749083'
        )
        OR d.distributorcode IN ('0012400070', '0012400071', '0012400072')
        OR (
            d.distributornameabbreviationkanji NOT LIKE 'LFS%'
            AND d.distributornameabbreviationkanji NOT LIKE 'IART%'
            AND d.distributornameabbreviationkanji NOT LIKE N'[[]削除]IART%'
            AND d.accountgroup = 'Z005'
            AND cm.kna1_bran1 = '0100'
            AND cm.kna1_bran2 = '9000'
            AND d.distributorcode COLLATE Latin1_General_100_BIN2_UTF8 NOT IN (SELECT CustomerNumber FROM [dbo].[T_Amberjack_CodeList])
        );

        -- END JJ_BRANCH_SELECT
        SELECT @JJBranchRows = COUNT_BIG(*) - @HospitalRows - @DistributorRows FROM [#AccountCandidates];

        SET @StepName = 'UNION_AND_VALIDATE';
        CREATE TABLE [#AccountFinal]
        (
            [jnjjapan_accounttype] int NULL,
            [jnjjapan_accountcode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [accountnumber] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [name] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_officialname__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountnameabbr__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_managementbodyc] int NULL,
            [jnjjapan_integratedcivilservantflag] int NULL,
            [jnjjapan_totalbedcount__c] int NULL,
            [jnjjapan_postalcode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_state__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_city__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_street__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_representativename__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_ultfacilitysegment] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_ulthospitalcodec] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountnameult__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_officialnameultc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_postalcodeultc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_stateultc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_cityultc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_streetult__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [telephone1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [fax] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountnamekana__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_addresskana__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_status__c] int NULL,
            [jnjjapan_hospitaltype__c] int NULL,
            [jnjjapan_clinicaltraininghospital__c] bit NULL,
            [jnjjapan_specialityhospital__c] bit NULL,
            [jnjjapan_distributorname__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_headdistributorcode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_headdistributorname__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_billtodistributorcode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_billtodistributorflag] bit NULL,
            [jnjjapan_billtodistributorname__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_issapmaster] bit NULL,
            [jnjjapan_jisprefecturecode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_btbshiptocode__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_mch_flag_ethicon__c] bit NULL,
            [jnjjapan_isorderblock__c] bit NULL,
            [jnjjapan_ismedicinematerial__c] bit NULL,
            [jnjjapan_ispoisonousmaterial__c] bit NULL,
            [jnjjapan_displayinportal] bit NULL,
            [jnjjapan_legacyaccountcode] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_btbaccountgroup] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_btbindustrycode1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_btbindustrycode2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagermip__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerenergy__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanageras__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerwc1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerwc2__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerwc3] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbwc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbio2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbio3] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercodmancns__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanageresales2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanageresales3] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerethicon1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerethicon2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerbw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanager2bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanager3bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanager4bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercnv1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercnv2] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagercodmancnv__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_region_energy__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibleregionbio__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_region_bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibleregioncnv__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibleregionwc__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_district_energy__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibledistrictbio__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsible_district_bw__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibledistrictcnv__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_responsibledistrictwc__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorymip__c] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorywc1] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorycordisc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorybwc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL,
            [jnjjapan_accountmanagerhistorycodmancnvc] varchar(max) COLLATE Latin1_General_100_BIN2_UTF8 NULL
        ) WITH (DISTRIBUTION = ROUND_ROBIN);
        INSERT INTO [#AccountFinal]
        (
            [jnjjapan_accounttype],
            [jnjjapan_accountcode__c],
            [accountnumber],
            [name],
            [jnjjapan_officialname__c],
            [jnjjapan_accountnameabbr__c],
            [jnjjapan_managementbodyc],
            [jnjjapan_integratedcivilservantflag],
            [jnjjapan_totalbedcount__c],
            [jnjjapan_postalcode__c],
            [jnjjapan_state__c],
            [jnjjapan_city__c],
            [jnjjapan_street__c],
            [jnjjapan_representativename__c],
            [jnjjapan_ultfacilitysegment],
            [jnjjapan_ulthospitalcodec],
            [jnjjapan_accountnameult__c],
            [jnjjapan_officialnameultc],
            [jnjjapan_postalcodeultc],
            [jnjjapan_stateultc],
            [jnjjapan_cityultc],
            [jnjjapan_streetult__c],
            [telephone1],
            [fax],
            [jnjjapan_accountnamekana__c],
            [jnjjapan_addresskana__c],
            [jnjjapan_status__c],
            [jnjjapan_hospitaltype__c],
            [jnjjapan_clinicaltraininghospital__c],
            [jnjjapan_specialityhospital__c],
            [jnjjapan_distributorname__c],
            [jnjjapan_headdistributorcode__c],
            [jnjjapan_headdistributorname__c],
            [jnjjapan_billtodistributorcode__c],
            [jnjjapan_billtodistributorflag],
            [jnjjapan_billtodistributorname__c],
            [jnjjapan_issapmaster],
            [jnjjapan_jisprefecturecode__c],
            [jnjjapan_btbshiptocode__c],
            [jnjjapan_mch_flag_ethicon__c],
            [jnjjapan_isorderblock__c],
            [jnjjapan_ismedicinematerial__c],
            [jnjjapan_ispoisonousmaterial__c],
            [jnjjapan_displayinportal],
            [jnjjapan_legacyaccountcode],
            [jnjjapan_btbaccountgroup],
            [jnjjapan_btbindustrycode1],
            [jnjjapan_btbindustrycode2],
            [jnjjapan_accountmanagermip__c],
            [jnjjapan_accountmanagerenergy__c],
            [jnjjapan_accountmanageras__c],
            [jnjjapan_accountmanagerwc1],
            [jnjjapan_accountmanagerwc2__c],
            [jnjjapan_accountmanagerwc3],
            [jnjjapan_accountmanagerbwc],
            [jnjjapan_accountmanagerbio2],
            [jnjjapan_accountmanagerbio3],
            [jnjjapan_accountmanagercodmancns__c],
            [jnjjapan_accountmanageresales2],
            [jnjjapan_accountmanageresales3],
            [jnjjapan_accountmanagerethicon1],
            [jnjjapan_accountmanagerethicon2],
            [jnjjapan_accountmanagerbw__c],
            [jnjjapan_accountmanager2bw__c],
            [jnjjapan_accountmanager3bw__c],
            [jnjjapan_accountmanager4bw__c],
            [jnjjapan_accountmanagercnv1],
            [jnjjapan_accountmanagercnv2],
            [jnjjapan_accountmanagercodmancnv__c],
            [jnjjapan_responsible_region_energy__c],
            [jnjjapan_responsibleregionbio__c],
            [jnjjapan_responsible_region_bw__c],
            [jnjjapan_responsibleregioncnv__c],
            [jnjjapan_responsibleregionwc__c],
            [jnjjapan_responsible_district_energy__c],
            [jnjjapan_responsibledistrictbio__c],
            [jnjjapan_responsible_district_bw__c],
            [jnjjapan_responsibledistrictcnv__c],
            [jnjjapan_responsibledistrictwc__c],
            [jnjjapan_accountmanagerhistorymip__c],
            [jnjjapan_accountmanagerhistorywc1],
            [jnjjapan_accountmanagerhistorycordisc],
            [jnjjapan_accountmanagerhistorybwc],
            [jnjjapan_accountmanagerhistorycodmancnvc]
        )
        SELECT DISTINCT
            [jnjjapan_accounttype],
            [jnjjapan_accountcode__c],
            [accountnumber],
            [name],
            [jnjjapan_officialname__c],
            [jnjjapan_accountnameabbr__c],
            [jnjjapan_managementbodyc],
            [jnjjapan_integratedcivilservantflag],
            [jnjjapan_totalbedcount__c],
            [jnjjapan_postalcode__c],
            [jnjjapan_state__c],
            [jnjjapan_city__c],
            [jnjjapan_street__c],
            [jnjjapan_representativename__c],
            [jnjjapan_ultfacilitysegment],
            [jnjjapan_ulthospitalcodec],
            [jnjjapan_accountnameult__c],
            [jnjjapan_officialnameultc],
            [jnjjapan_postalcodeultc],
            [jnjjapan_stateultc],
            [jnjjapan_cityultc],
            [jnjjapan_streetult__c],
            [telephone1],
            [fax],
            [jnjjapan_accountnamekana__c],
            [jnjjapan_addresskana__c],
            [jnjjapan_status__c],
            [jnjjapan_hospitaltype__c],
            [jnjjapan_clinicaltraininghospital__c],
            [jnjjapan_specialityhospital__c],
            [jnjjapan_distributorname__c],
            [jnjjapan_headdistributorcode__c],
            [jnjjapan_headdistributorname__c],
            [jnjjapan_billtodistributorcode__c],
            [jnjjapan_billtodistributorflag],
            [jnjjapan_billtodistributorname__c],
            [jnjjapan_issapmaster],
            [jnjjapan_jisprefecturecode__c],
            [jnjjapan_btbshiptocode__c],
            [jnjjapan_mch_flag_ethicon__c],
            [jnjjapan_isorderblock__c],
            [jnjjapan_ismedicinematerial__c],
            [jnjjapan_ispoisonousmaterial__c],
            [jnjjapan_displayinportal],
            [jnjjapan_legacyaccountcode],
            [jnjjapan_btbaccountgroup],
            [jnjjapan_btbindustrycode1],
            [jnjjapan_btbindustrycode2],
            [jnjjapan_accountmanagermip__c],
            [jnjjapan_accountmanagerenergy__c],
            [jnjjapan_accountmanageras__c],
            [jnjjapan_accountmanagerwc1],
            [jnjjapan_accountmanagerwc2__c],
            [jnjjapan_accountmanagerwc3],
            [jnjjapan_accountmanagerbwc],
            [jnjjapan_accountmanagerbio2],
            [jnjjapan_accountmanagerbio3],
            [jnjjapan_accountmanagercodmancns__c],
            [jnjjapan_accountmanageresales2],
            [jnjjapan_accountmanageresales3],
            [jnjjapan_accountmanagerethicon1],
            [jnjjapan_accountmanagerethicon2],
            [jnjjapan_accountmanagerbw__c],
            [jnjjapan_accountmanager2bw__c],
            [jnjjapan_accountmanager3bw__c],
            [jnjjapan_accountmanager4bw__c],
            [jnjjapan_accountmanagercnv1],
            [jnjjapan_accountmanagercnv2],
            [jnjjapan_accountmanagercodmancnv__c],
            [jnjjapan_responsible_region_energy__c],
            [jnjjapan_responsibleregionbio__c],
            [jnjjapan_responsible_region_bw__c],
            [jnjjapan_responsibleregioncnv__c],
            [jnjjapan_responsibleregionwc__c],
            [jnjjapan_responsible_district_energy__c],
            [jnjjapan_responsibledistrictbio__c],
            [jnjjapan_responsible_district_bw__c],
            [jnjjapan_responsibledistrictcnv__c],
            [jnjjapan_responsibledistrictwc__c],
            [jnjjapan_accountmanagerhistorymip__c],
            [jnjjapan_accountmanagerhistorywc1],
            [jnjjapan_accountmanagerhistorycordisc],
            [jnjjapan_accountmanagerhistorybwc],
            [jnjjapan_accountmanagerhistorycodmancnvc]
        FROM [#AccountCandidates];
        -- 3区分のUNIONと同じ集合。全84列が一致する重複だけを除去する。
        SELECT @OutputRows = COUNT_BIG(*) FROM [#AccountFinal];

        IF EXISTS
        (
            SELECT 1 FROM [#AccountFinal]
            WHERE NULLIF(TRIM(jnjjapan_accountcode__c), '') IS NULL
               OR NULLIF(TRIM([name]), '') IS NULL OR jnjjapan_accounttype IS NULL
        )
        BEGIN
            ;THROW 52030, 'Account code, account type or name is missing.', 1;
        END;

        IF EXISTS
        (
            SELECT jnjjapan_accountcode__c FROM [#AccountFinal]
            GROUP BY jnjjapan_accountcode__c HAVING COUNT_BIG(*) > 1
        )
        BEGIN
            ;THROW 52031, 'Conflicting rows remain for one account code after UNION. No arbitrary winner was selected.', 1;
        END;

        IF EXISTS
        (
            SELECT 1 FROM [#AccountFinal]
            WHERE jnjjapan_accounttype NOT IN (100000002,731840000,100000004,731840002,731840004)
               OR jnjjapan_status__c NOT IN (0,1)
               OR jnjjapan_managementbodyc NOT BETWEEN 731840000 AND 731840061
               OR jnjjapan_integratedcivilservantflag NOT BETWEEN 731840000 AND 731840003
               OR jnjjapan_hospitaltype__c NOT BETWEEN 731840002 AND 731840009
        )
        BEGIN
            ;THROW 52032, 'A choice or status value is outside the ACCOUNT.xlsx output domain.', 1;
        END;

        -- OUTPUT!E12の000-0000形式。空文字や桁超過を切捨てで救済しない。
        IF EXISTS
        (
            SELECT 1 FROM [#AccountFinal]
            WHERE jnjjapan_postalcode__c IS NOT NULL
              AND (DATALENGTH(jnjjapan_postalcode__c) <> 8
                   OR jnjjapan_postalcode__c NOT LIKE '[0-9][0-9][0-9]-[0-9][0-9][0-9][0-9]')
        )
        BEGIN
            ;THROW 52033, 'A postal code is not in the required 000-0000 format.', 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountcode__c]) > 20)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountcode__c (UTF-8 bytes > 20).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([accountnumber]) > 20)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: accountnumber (UTF-8 bytes > 20).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([name]) > 160)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: name (UTF-8 bytes > 160).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_officialname__c]) > 80)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_officialname__c (UTF-8 bytes > 80).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountnameabbr__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountnameabbr__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_postalcode__c]) > 100)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_postalcode__c (UTF-8 bytes > 100).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_state__c]) > 100)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_state__c (UTF-8 bytes > 100).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_city__c]) > 150)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_city__c (UTF-8 bytes > 150).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_street__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_street__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_representativename__c]) > 100)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_representativename__c (UTF-8 bytes > 100).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_ultfacilitysegment]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_ultfacilitysegment (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_ulthospitalcodec]) > 20)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_ulthospitalcodec (UTF-8 bytes > 20).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountnameult__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountnameult__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_officialnameultc]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_officialnameultc (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_postalcodeultc]) > 100)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_postalcodeultc (UTF-8 bytes > 100).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_stateultc]) > 40)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_stateultc (UTF-8 bytes > 40).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_cityultc]) > 80)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_cityultc (UTF-8 bytes > 80).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_streetult__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_streetult__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([telephone1]) > 50)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: telephone1 (UTF-8 bytes > 50).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([fax]) > 50)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: fax (UTF-8 bytes > 50).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountnamekana__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountnamekana__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_addresskana__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_addresskana__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_distributorname__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_distributorname__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_headdistributorcode__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_headdistributorcode__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_headdistributorname__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_headdistributorname__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_billtodistributorcode__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_billtodistributorcode__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_billtodistributorname__c]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_billtodistributorname__c (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_jisprefecturecode__c]) > 100)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_jisprefecturecode__c (UTF-8 bytes > 100).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_btbshiptocode__c]) > 20)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_btbshiptocode__c (UTF-8 bytes > 20).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_legacyaccountcode]) > 100)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_legacyaccountcode (UTF-8 bytes > 100).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_btbaccountgroup]) > 255)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_btbaccountgroup (UTF-8 bytes > 255).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_btbindustrycode1]) > 4)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_btbindustrycode1 (UTF-8 bytes > 4).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_btbindustrycode2]) > 4)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_btbindustrycode2 (UTF-8 bytes > 4).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagermip__c]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagermip__c (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerenergy__c]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerenergy__c (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanageras__c]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanageras__c (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerwc1]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerwc1 (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerwc2__c]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerwc2__c (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerwc3]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerwc3 (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerbwc]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerbwc (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerbio2]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerbio2 (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerbio3]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerbio3 (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagercodmancns__c]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagercodmancns__c (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanageresales2]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanageresales2 (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanageresales3]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanageresales3 (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerethicon1]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerethicon1 (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerethicon2]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerethicon2 (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerbw__c]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerbw__c (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanager2bw__c]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanager2bw__c (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanager3bw__c]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanager3bw__c (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanager4bw__c]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanager4bw__c (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagercnv1]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagercnv1 (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagercnv2]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagercnv2 (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagercodmancnv__c]) > 36)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagercodmancnv__c (UTF-8 bytes > 36).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_responsible_region_energy__c]) > 200)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_responsible_region_energy__c (UTF-8 bytes > 200).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_responsibleregionbio__c]) > 200)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_responsibleregionbio__c (UTF-8 bytes > 200).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_responsible_region_bw__c]) > 200)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_responsible_region_bw__c (UTF-8 bytes > 200).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_responsibleregioncnv__c]) > 200)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_responsibleregioncnv__c (UTF-8 bytes > 200).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_responsibleregionwc__c]) > 200)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_responsibleregionwc__c (UTF-8 bytes > 200).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_responsible_district_energy__c]) > 200)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_responsible_district_energy__c (UTF-8 bytes > 200).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_responsibledistrictbio__c]) > 200)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_responsibledistrictbio__c (UTF-8 bytes > 200).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_responsible_district_bw__c]) > 200)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_responsible_district_bw__c (UTF-8 bytes > 200).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_responsibledistrictcnv__c]) > 200)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_responsibledistrictcnv__c (UTF-8 bytes > 200).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_responsibledistrictwc__c]) > 200)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_responsibledistrictwc__c (UTF-8 bytes > 200).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerhistorymip__c]) > 32768)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerhistorymip__c (UTF-8 bytes > 32768).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerhistorywc1]) > 1048576)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerhistorywc1 (UTF-8 bytes > 1048576).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerhistorycordisc]) > 32768)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerhistorycordisc (UTF-8 bytes > 32768).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerhistorybwc]) > 32768)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerhistorybwc (UTF-8 bytes > 32768).';
            ;THROW 52034, @ValidationError, 1;
        END;

        IF EXISTS (SELECT 1 FROM [#AccountFinal] WHERE DATALENGTH([jnjjapan_accountmanagerhistorycodmancnvc]) > 32768)
        BEGIN
            SET @ValidationError = N'ACCOUNT.xlsx length exceeded: jnjjapan_accountmanagerhistorycodmancnvc (UTF-8 bytes > 32768).';
            ;THROW 52034, @ValidationError, 1;
        END;

        -- 全ての品質検証が通ってから既存stgを置換する。空集合も仕様の抽出結果として反映する。
        -- 全件置換・成功ログを同一トランザクションで確定し、失敗時は旧stgへ戻す。
        SET @StepName = 'REPLACE_ACCOUNT_STG';
        DELETE FROM [dbo].[T_account_stg];

        INSERT INTO [dbo].[T_account_stg]
        (
            [jnjjapan_accounttype],
            [jnjjapan_accountcode__c],
            [accountnumber],
            [name],
            [jnjjapan_officialname__c],
            [jnjjapan_accountnameabbr__c],
            [jnjjapan_managementbodyc],
            [jnjjapan_integratedcivilservantflag],
            [jnjjapan_totalbedcount__c],
            [jnjjapan_postalcode__c],
            [jnjjapan_state__c],
            [jnjjapan_city__c],
            [jnjjapan_street__c],
            [jnjjapan_representativename__c],
            [jnjjapan_ultfacilitysegment],
            [jnjjapan_ulthospitalcodec],
            [jnjjapan_accountnameult__c],
            [jnjjapan_officialnameultc],
            [jnjjapan_postalcodeultc],
            [jnjjapan_stateultc],
            [jnjjapan_cityultc],
            [jnjjapan_streetult__c],
            [telephone1],
            [fax],
            [jnjjapan_accountnamekana__c],
            [jnjjapan_addresskana__c],
            [jnjjapan_status__c],
            [jnjjapan_hospitaltype__c],
            [jnjjapan_clinicaltraininghospital__c],
            [jnjjapan_specialityhospital__c],
            [jnjjapan_distributorname__c],
            [jnjjapan_headdistributorcode__c],
            [jnjjapan_headdistributorname__c],
            [jnjjapan_billtodistributorcode__c],
            [jnjjapan_billtodistributorflag],
            [jnjjapan_billtodistributorname__c],
            [jnjjapan_issapmaster],
            [jnjjapan_jisprefecturecode__c],
            [jnjjapan_btbshiptocode__c],
            [jnjjapan_mch_flag_ethicon__c],
            [jnjjapan_isorderblock__c],
            [jnjjapan_ismedicinematerial__c],
            [jnjjapan_ispoisonousmaterial__c],
            [jnjjapan_displayinportal],
            [jnjjapan_legacyaccountcode],
            [jnjjapan_btbaccountgroup],
            [jnjjapan_btbindustrycode1],
            [jnjjapan_btbindustrycode2],
            [jnjjapan_accountmanagermip__c],
            [jnjjapan_accountmanagerenergy__c],
            [jnjjapan_accountmanageras__c],
            [jnjjapan_accountmanagerwc1],
            [jnjjapan_accountmanagerwc2__c],
            [jnjjapan_accountmanagerwc3],
            [jnjjapan_accountmanagerbwc],
            [jnjjapan_accountmanagerbio2],
            [jnjjapan_accountmanagerbio3],
            [jnjjapan_accountmanagercodmancns__c],
            [jnjjapan_accountmanageresales2],
            [jnjjapan_accountmanageresales3],
            [jnjjapan_accountmanagerethicon1],
            [jnjjapan_accountmanagerethicon2],
            [jnjjapan_accountmanagerbw__c],
            [jnjjapan_accountmanager2bw__c],
            [jnjjapan_accountmanager3bw__c],
            [jnjjapan_accountmanager4bw__c],
            [jnjjapan_accountmanagercnv1],
            [jnjjapan_accountmanagercnv2],
            [jnjjapan_accountmanagercodmancnv__c],
            [jnjjapan_responsible_region_energy__c],
            [jnjjapan_responsibleregionbio__c],
            [jnjjapan_responsible_region_bw__c],
            [jnjjapan_responsibleregioncnv__c],
            [jnjjapan_responsibleregionwc__c],
            [jnjjapan_responsible_district_energy__c],
            [jnjjapan_responsibledistrictbio__c],
            [jnjjapan_responsible_district_bw__c],
            [jnjjapan_responsibledistrictcnv__c],
            [jnjjapan_responsibledistrictwc__c],
            [jnjjapan_accountmanagerhistorymip__c],
            [jnjjapan_accountmanagerhistorywc1],
            [jnjjapan_accountmanagerhistorycordisc],
            [jnjjapan_accountmanagerhistorybwc],
            [jnjjapan_accountmanagerhistorycodmancnvc]
        )
        SELECT
            [jnjjapan_accounttype],
            [jnjjapan_accountcode__c],
            [accountnumber],
            [name],
            [jnjjapan_officialname__c],
            [jnjjapan_accountnameabbr__c],
            [jnjjapan_managementbodyc],
            [jnjjapan_integratedcivilservantflag],
            [jnjjapan_totalbedcount__c],
            [jnjjapan_postalcode__c],
            [jnjjapan_state__c],
            [jnjjapan_city__c],
            [jnjjapan_street__c],
            [jnjjapan_representativename__c],
            [jnjjapan_ultfacilitysegment],
            [jnjjapan_ulthospitalcodec],
            [jnjjapan_accountnameult__c],
            [jnjjapan_officialnameultc],
            [jnjjapan_postalcodeultc],
            [jnjjapan_stateultc],
            [jnjjapan_cityultc],
            [jnjjapan_streetult__c],
            [telephone1],
            [fax],
            [jnjjapan_accountnamekana__c],
            [jnjjapan_addresskana__c],
            [jnjjapan_status__c],
            [jnjjapan_hospitaltype__c],
            [jnjjapan_clinicaltraininghospital__c],
            [jnjjapan_specialityhospital__c],
            [jnjjapan_distributorname__c],
            [jnjjapan_headdistributorcode__c],
            [jnjjapan_headdistributorname__c],
            [jnjjapan_billtodistributorcode__c],
            [jnjjapan_billtodistributorflag],
            [jnjjapan_billtodistributorname__c],
            [jnjjapan_issapmaster],
            [jnjjapan_jisprefecturecode__c],
            [jnjjapan_btbshiptocode__c],
            [jnjjapan_mch_flag_ethicon__c],
            [jnjjapan_isorderblock__c],
            [jnjjapan_ismedicinematerial__c],
            [jnjjapan_ispoisonousmaterial__c],
            [jnjjapan_displayinportal],
            [jnjjapan_legacyaccountcode],
            [jnjjapan_btbaccountgroup],
            [jnjjapan_btbindustrycode1],
            [jnjjapan_btbindustrycode2],
            [jnjjapan_accountmanagermip__c],
            [jnjjapan_accountmanagerenergy__c],
            [jnjjapan_accountmanageras__c],
            [jnjjapan_accountmanagerwc1],
            [jnjjapan_accountmanagerwc2__c],
            [jnjjapan_accountmanagerwc3],
            [jnjjapan_accountmanagerbwc],
            [jnjjapan_accountmanagerbio2],
            [jnjjapan_accountmanagerbio3],
            [jnjjapan_accountmanagercodmancns__c],
            [jnjjapan_accountmanageresales2],
            [jnjjapan_accountmanageresales3],
            [jnjjapan_accountmanagerethicon1],
            [jnjjapan_accountmanagerethicon2],
            [jnjjapan_accountmanagerbw__c],
            [jnjjapan_accountmanager2bw__c],
            [jnjjapan_accountmanager3bw__c],
            [jnjjapan_accountmanager4bw__c],
            [jnjjapan_accountmanagercnv1],
            [jnjjapan_accountmanagercnv2],
            [jnjjapan_accountmanagercodmancnv__c],
            [jnjjapan_responsible_region_energy__c],
            [jnjjapan_responsibleregionbio__c],
            [jnjjapan_responsible_region_bw__c],
            [jnjjapan_responsibleregioncnv__c],
            [jnjjapan_responsibleregionwc__c],
            [jnjjapan_responsible_district_energy__c],
            [jnjjapan_responsibledistrictbio__c],
            [jnjjapan_responsible_district_bw__c],
            [jnjjapan_responsibledistrictcnv__c],
            [jnjjapan_responsibledistrictwc__c],
            [jnjjapan_accountmanagerhistorymip__c],
            [jnjjapan_accountmanagerhistorywc1],
            [jnjjapan_accountmanagerhistorycordisc],
            [jnjjapan_accountmanagerhistorybwc],
            [jnjjapan_accountmanagerhistorycodmancnvc]
        FROM [#AccountFinal];

        IF (SELECT COUNT_BIG(*) FROM [dbo].[T_account_stg]) <> @OutputRows
        BEGIN
            ;THROW 52035, 'T_account_stg row count does not match the validated source result.', 1;
        END;

        SET @StepName = 'CLEANUP_TEMP_TABLES';
        DROP TABLE [#AccountFinal];
        DROP TABLE [#AccountCandidates];
        DROP TABLE [#HistoryWide];
        DROP TABLE [#SalesHistory];
        DROP TABLE [#RepWide];
        DROP TABLE [#RepResolved];
        DROP TABLE [#UserMap];
        DROP TABLE [#RepChosen];
        DROP TABLE [#RepCandidate];
        DROP TABLE [#SecondaryRep];
        DROP TABLE [#PrimaryRep];
        DROP TABLE [#OpenConversion];
        DROP TABLE [#Poison];
        DROP TABLE [#Medicine];
        DROP TABLE [#BillTo];
        DROP TABLE [#Mch];
        DROP TABLE [#Postcode2];
        DROP TABLE [#Postcode1];
        DROP TABLE [#ShipTo];

        SET @StepName = 'SUCCESS_LOG';

        INSERT INTO [dbo].[T_AccountProcessLog] (RunId, PipelineRunId, ProcedureName, StepName, EventType, EventTimeUtc, AsOfDate, HospitalRows, DistributorRows, JJBranchRows, OutputRows, ErrorNumber, ErrorLine, ErrorMessage)
        VALUES (@RunId, @PipelineRunId, 'dbo.PROC_CreateAccountStg', @StepName, 'SUCCEEDED', SYSUTCDATETIME(), @AsOfDate, @HospitalRows, @DistributorRows, @JJBranchRows, @OutputRows, NULL, NULL, NULL);

        SET @StepName = 'COMMIT';
        COMMIT TRANSACTION;
        SET @OwnTransaction = 0;

    END TRY
    BEGIN CATCH
        DECLARE @ErrorNumber int = ERROR_NUMBER();
        -- Fabric Warehouseではエラー行番号を取得しない。発生工程はStepNameで追跡する。
        DECLARE @ErrorLine int = NULL;
        DECLARE @ErrorMessage nvarchar(4000) = ERROR_MESSAGE();
        IF @OwnTransaction = 1 AND @@TRANCOUNT > 0
        BEGIN
            ROLLBACK TRANSACTION;
        END;
        -- 接続断・ROLLBACK失敗・同一階層のコンパイル失敗はSQLログだけで捕捉できない。
        BEGIN TRY
            INSERT INTO [dbo].[T_AccountProcessLog] (RunId, PipelineRunId, ProcedureName, StepName, EventType, EventTimeUtc, AsOfDate, HospitalRows, DistributorRows, JJBranchRows, OutputRows, ErrorNumber, ErrorLine, ErrorMessage)
            VALUES (@RunId, @PipelineRunId, 'dbo.PROC_CreateAccountStg', @StepName,
                    'FAILED', SYSUTCDATETIME(), @AsOfDate,
                    @HospitalRows, @DistributorRows, @JJBranchRows, @OutputRows,
                    @ErrorNumber, @ErrorLine,
                    CONVERT(varchar(max), @ErrorMessage COLLATE Latin1_General_100_BIN2_UTF8));
        END TRY
        BEGIN CATCH
            SELECT @RunId AS RunId, @ErrorNumber AS OriginalErrorNumber,
                   @ErrorMessage AS OriginalErrorMessage,
                   ERROR_NUMBER() AS LogErrorNumber, ERROR_MESSAGE() AS LogErrorMessage;
        END CATCH;
        ;THROW;
    END CATCH;
END;
