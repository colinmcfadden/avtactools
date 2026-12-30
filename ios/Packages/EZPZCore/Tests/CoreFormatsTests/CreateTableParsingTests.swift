import Testing

@testable import CoreFormats

/// Column names are read out of the `CREATE TABLE` text SQLite keeps, which can be written in many ways. Android's
/// CreateTableParsingTest.
struct CreateTableParsingTests {
    func names(_ sql: String) -> [String] { parseColumns(sql).names }
    func alias(_ sql: String) -> Int { parseColumns(sql).rowIdColumn }

    @Test func plainColumnsWithTypesAndConstraints() {
        #expect(names("CREATE TABLE T (ID INTEGER NOT NULL, NAME TEXT(50) DEFAULT 'x', N DOUBLE)") == ["ID", "NAME", "N"])
        #expect(names("CREATE TABLE T (A)") == ["A"])
        #expect(names("CREATE TABLE T(A,B)") == ["A", "B"])
        #expect(names("CREATE TABLE T ()") == [])
        #expect(names("") == [])
    }

    @Test func aQuotedNameKeepsItsSpacesAndItsPunctuation() {
        #expect(
            names(#"CREATE TABLE "T" ("My Col" TEXT, [b] INT, `c d` X, "e,f" Y, "g""h" Z, "i]j" W)"#)
                == ["My Col", "b", "c d", "e,f", "g\"h", "i]j"])
        #expect(names("CREATE TABLE T ([a b] TEXT)") == ["a b"])
    }

    @Test func tableConstraintsAreNotColumns() {
        let sql = """
            CREATE TABLE T (A INT, B INT, CONSTRAINT pk PRIMARY KEY (A, B), UNIQUE (B), CHECK (A > 0),
                FOREIGN KEY (B) REFERENCES U (X), PRIMARY KEY (A))
            """
        #expect(names(sql) == ["A", "B"])
    }

    @Test func aColumnWhoseNameStartsLikeAConstraintIsAColumn() {
        #expect(
            names("CREATE TABLE T (CHECKED INT, UNIQUEID INT, PRIMARYKEY2 INT, CONSTRAINTS INT)")
                == ["CHECKED", "UNIQUEID", "PRIMARYKEY2", "CONSTRAINTS"])
    }

    @Test func commasInsideBracketsStringsAndCommentsDoNotSplit() {
        #expect(
            names("CREATE TABLE T (A TEXT DEFAULT 'x,y', B NUMERIC CHECK (B IN (1, 2, 3)), C DEFAULT (max(1, 2)))") == ["A", "B", "C"])
        #expect(names("CREATE TABLE T (A INT, -- a comment, with a comma\n B INT /* and (another, one */)") == ["A", "B"])
        #expect(names("CREATE TABLE T (A TEXT DEFAULT 'it''s, ok', B INT)") == ["A", "B"])
    }

    @Test func whatFollowsTheClosingBracketIsNotAColumn() {
        #expect(names("CREATE TABLE T (A INT, B INT) WITHOUT ROWID") == ["A", "B"])
        #expect(names("CREATE TABLE \"a(b\" (A INT)") == ["A"])
    }

    @Test func theTemplatesOwnSchemaReads() {
        let sql =
            "CREATE TABLE SYSTEM (SYSTEM_CODE LONG DEFAULT 0,SYSTEM_GROUP LONG DEFAULT 0,SYSTEM_NAME TEXT(50),EQUIPMENT_FKEY LONG DEFAULT 0,"
            + "USE_ENGAGEMENT INTEGER NOT NULL,USE_DETECTION INTEGER NOT NULL,CONSTRAINT PrimaryKey PRIMARY KEY (SYSTEM_CODE))"
        #expect(names(sql) == ["SYSTEM_CODE", "SYSTEM_GROUP", "SYSTEM_NAME", "EQUIPMENT_FKEY", "USE_ENGAGEMENT", "USE_DETECTION"])
        #expect(alias(sql) == -1)  // LONG is not INTEGER: SYSTEM_CODE is stored, not an alias
    }

    @Test func anIntegerPrimaryKeyIsTheRowIdWhereverItIsAndHoweverItIsWritten() {
        #expect(alias("CREATE TABLE T (ID INTEGER PRIMARY KEY, A)") == 0)
        #expect(alias("CREATE TABLE T (id integer primary key autoincrement, A)") == 0)
        #expect(alias("CREATE TABLE T (A, ID INTEGER NOT NULL PRIMARY KEY)") == 1)
        #expect(alias("CREATE TABLE T (ID INTEGER, A, PRIMARY KEY (ID))") == 0)
        #expect(alias("CREATE TABLE T (ID INTEGER, A, CONSTRAINT pk PRIMARY KEY (id))") == 0)
    }

    @Test func whatIsNotARowIdAlias() {
        #expect(alias("CREATE TABLE T (ID INT PRIMARY KEY, A)") == -1)  // INT is not INTEGER
        #expect(alias("CREATE TABLE T (ID INTEGER, A)") == -1)  // no key
        #expect(alias("CREATE TABLE T (ID INTEGER PRIMARY KEY DESC, A)") == -1)  // SQLite's one exception
        #expect(alias("CREATE TABLE T (ID INTEGER, A, PRIMARY KEY (ID, A))") == -1)  // composite
        #expect(alias("CREATE TABLE T (ID INTEGER(4) PRIMARY KEY, A)") == -1)
        #expect(alias("CREATE TABLE T (A TEXT DEFAULT 'INTEGER PRIMARY KEY', B)") == -1)
    }

    /// Not in Android's: the keywords are ASCII, as SQLite and the web read them. Kotlin's case folding is Unicode's, where `ſ` stands
    /// for `S` and the Kelvin sign for `K`.
    @Test func keywordsAreAsciiInEitherCaseAndNothingElse() {
        #expect(alias("CREATE TABLE T (ID INTEGER PRIMARY \u{212A}EY, A)") == -1)
        #expect(names("CREATE TABLE T (A INT, CON\u{17F}TRAINT pk PRIMARY KEY (A))") == ["A", "CON\u{17F}TRAINT"])
        #expect(alias("CREATE TABLE T (ID Integer Primary Key, A)") == 0)
    }
}
