
#import "IdempotencyManager.h"
#import <sqlite3.h>

@interface IdempotencyManager ()

@property (nonatomic, assign) sqlite3 *database;

@end

@implementation IdempotencyManager

- (instancetype)initWithDatabasePath:(NSString *)databasePath {

    self = [super init];

    if (self) {

        _database = NULL;

        NSString *directory = [databasePath stringByDeletingLastPathComponent];

        NSError *directoryError = nil;

        [[NSFileManager defaultManager]
            createDirectoryAtPath:directory
            withIntermediateDirectories:YES
            attributes:nil
            error:&directoryError];

        if (directoryError != nil) {
            NSLog(@"Database directory error: %@", directoryError);
            return nil;
        }

        int result = sqlite3_open_v2(
            databasePath.UTF8String,
            &_database,
            SQLITE_OPEN_READWRITE |
            SQLITE_OPEN_CREATE |
            SQLITE_OPEN_FULLMUTEX,
            NULL
        );

        if (result != SQLITE_OK) {
            NSLog(@"SQLite open error: %s",
                  sqlite3_errmsg(_database));

            if (_database != NULL) {
                sqlite3_close(_database);
                _database = NULL;
            }

            return nil;
        }

        sqlite3_busy_timeout(_database, 5000);

        const char *sql =
            "CREATE TABLE IF NOT EXISTS idempotency_records ("
            "id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "merchant_id TEXT NOT NULL,"
            "idempotency_key TEXT NOT NULL,"
            "payload_json TEXT NOT NULL,"
            "status TEXT NOT NULL,"
            "response_json TEXT,"
            "created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
            "updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,"
            "UNIQUE(merchant_id, idempotency_key)"
            ");";

        char *errorMessage = NULL;

        result = sqlite3_exec(
            _database,
            sql,
            NULL,
            NULL,
            &errorMessage
        );

        if (result != SQLITE_OK) {

            NSLog(@"SQLite table error: %s",
                  errorMessage != NULL ? errorMessage : "Unknown error");

            sqlite3_free(errorMessage);
            sqlite3_close(_database);
            _database = NULL;

            return nil;
        }

        NSLog(@"Idempotency database initialized");
    }

    return self;
}

// MARK: - Claim Request

- (IdempotencyResult)claimRequestWithMerchantID:(NSString *)merchantID
                                  idempotencyKey:(NSString *)idempotencyKey
                                    payloadJSON:(NSString *)payloadJSON
                                      oldStatus:(NSString **)oldStatus
                                    oldResponse:(NSString **)oldResponse {

    @synchronized (self) {

        if (_database == NULL) {
            return IdempotencyResultError;
        }

        if (merchantID.length == 0 ||
            idempotencyKey.length == 0 ||
            payloadJSON.length == 0) {
            return IdempotencyResultError;
        }

        if (oldStatus != NULL) {
            *oldStatus = nil;
        }

        if (oldResponse != NULL) {
            *oldResponse = nil;
        }

        const char *selectSQL =
            "SELECT payload_json, status, response_json "
            "FROM idempotency_records "
            "WHERE merchant_id = ? AND idempotency_key = ?;";

        sqlite3_stmt *statement = NULL;

        int result = sqlite3_prepare_v2(
            _database,
            selectSQL,
            -1,
            &statement,
            NULL
        );

        if (result != SQLITE_OK) {
            return IdempotencyResultError;
        }

        sqlite3_bind_text(
            statement, 1,
            merchantID.UTF8String,
            -1, SQLITE_TRANSIENT
        );

        sqlite3_bind_text(
            statement, 2,
            idempotencyKey.UTF8String,
            -1, SQLITE_TRANSIENT
        );

        result = sqlite3_step(statement);

        if (result == SQLITE_ROW) {

            const unsigned char *storedPayload =
                sqlite3_column_text(statement, 0);

            const unsigned char *storedStatus =
                sqlite3_column_text(statement, 1);

            const unsigned char *storedResponse =
                sqlite3_column_text(statement, 2);

            NSString *existingPayload = storedPayload
                ? [NSString stringWithUTF8String:(const char *)storedPayload]
                : @"";

            NSString *existingStatus = storedStatus
                ? [NSString stringWithUTF8String:(const char *)storedStatus]
                : @"";

            NSString *existingResponse = storedResponse
                ? [NSString stringWithUTF8String:(const char *)storedResponse]
                : nil;

            sqlite3_finalize(statement);

            if (![existingPayload isEqualToString:payloadJSON]) {
                return IdempotencyResultConflict;
            }

            if (oldStatus != NULL) {
                *oldStatus = existingStatus;
            }

            if (oldResponse != NULL) {
                *oldResponse = existingResponse;
            }

            return IdempotencyResultExisting;
        }

        sqlite3_finalize(statement);

        if (result != SQLITE_DONE) {
            return IdempotencyResultError;
        }

        // No existing key: insert a new PROCESSING record.

        const char *insertSQL =
            "INSERT INTO idempotency_records "
            "(merchant_id, idempotency_key, payload_json, status) "
            "VALUES (?, ?, ?, 'PROCESSING');";

        statement = NULL;

        result = sqlite3_prepare_v2(
            _database,
            insertSQL,
            -1,
            &statement,
            NULL
        );

        if (result != SQLITE_OK) {
            return IdempotencyResultError;
        }

        sqlite3_bind_text(
            statement, 1,
            merchantID.UTF8String,
            -1, SQLITE_TRANSIENT
        );

        sqlite3_bind_text(
            statement, 2,
            idempotencyKey.UTF8String,
            -1, SQLITE_TRANSIENT
        );

        sqlite3_bind_text(
            statement, 3,
            payloadJSON.UTF8String,
            -1, SQLITE_TRANSIENT
        );

        result = sqlite3_step(statement);

        sqlite3_finalize(statement);

        if (result != SQLITE_DONE) {
            return IdempotencyResultError;
        }

        return IdempotencyResultNew;
    }
}

// MARK: - Update Transaction Status

- (BOOL)updateStatus:(NSString *)status
        responseJSON:(NSString *)responseJSON
          merchantID:(NSString *)merchantID
       idempotencyKey:(NSString *)idempotencyKey {

    @synchronized (self) {

        if (_database == NULL) {
            return NO;
        }

        const char *sql =
            "UPDATE idempotency_records "
            "SET status = ?, "
            "response_json = ?, "
            "updated_at = CURRENT_TIMESTAMP "
            "WHERE merchant_id = ? AND idempotency_key = ?;";

        sqlite3_stmt *statement = NULL;

        int result = sqlite3_prepare_v2(
            _database,
            sql,
            -1,
            &statement,
            NULL
        );

        if (result != SQLITE_OK) {
            return NO;
        }

        sqlite3_bind_text(
            statement, 1,
            status.UTF8String,
            -1, SQLITE_TRANSIENT
        );

        if (responseJSON != nil) {
            sqlite3_bind_text(
                statement, 2,
                responseJSON.UTF8String,
                -1, SQLITE_TRANSIENT
            );
        } else {
            sqlite3_bind_null(statement, 2);
        }

        sqlite3_bind_text(
            statement, 3,
            merchantID.UTF8String,
            -1, SQLITE_TRANSIENT
        );

        sqlite3_bind_text(
            statement, 4,
            idempotencyKey.UTF8String,
            -1, SQLITE_TRANSIENT
        );

        result = sqlite3_step(statement);

        BOOL success =
            result == SQLITE_DONE &&
            sqlite3_changes(_database) == 1;

        sqlite3_finalize(statement);

        return success;
    }
}

// MARK: - Fetch Record

- (BOOL)fetchRecordWithMerchantID:(NSString *)merchantID
                   idempotencyKey:(NSString *)idempotencyKey
                           status:(NSString **)status
                     responseJSON:(NSString **)responseJSON {

    @synchronized (self) {

        if (_database == NULL ||
            merchantID.length == 0 ||
            idempotencyKey.length == 0) {
            return NO;
        }

        const char *sql =
            "SELECT status, response_json FROM idempotency_records "
            "WHERE merchant_id = ? AND idempotency_key = ?;";

        sqlite3_stmt *statement = NULL;

        int result = sqlite3_prepare_v2(
            _database,
            sql,
            -1,
            &statement,
            NULL
        );

        if (result != SQLITE_OK) {
            return NO;
        }

        sqlite3_bind_text(statement, 1,
                          merchantID.UTF8String, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(statement, 2,
                          idempotencyKey.UTF8String, -1, SQLITE_TRANSIENT);

        result = sqlite3_step(statement);

        if (result != SQLITE_ROW) {
            sqlite3_finalize(statement);
            return NO;
        }

        const unsigned char *storedStatus = sqlite3_column_text(statement, 0);
        const unsigned char *storedResponse = sqlite3_column_text(statement, 1);

        if (status != NULL) {
            *status = storedStatus
                ? [NSString stringWithUTF8String:(const char *)storedStatus]
                : @"";
        }

        if (responseJSON != NULL) {
            *responseJSON = storedResponse
                ? [NSString stringWithUTF8String:(const char *)storedResponse]
                : nil;
        }

        sqlite3_finalize(statement);

        return YES;
    }
}

// MARK: - Deallocation

- (void)dealloc {

    if (_database != NULL) {
        sqlite3_close(_database);
        _database = NULL;
    }
}

@end

