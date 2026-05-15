/**
 * @description Selective SOQL patterns for Large Data Volume objects.
 *              All queries use indexed filters, bind variables, and governor-limit guards.
 * @author Subi Devasia
 * @github github.com/subidevasia/ldv-soql-patterns
 */
public with sharing class SelectiveSoqlPatterns {

    private static final Integer QUERY_GOVERNOR_BUFFER = 5;
    private static final Integer DEFAULT_CHUNK_SIZE = 10000;
    private static final Integer MAX_SAFE_OFFSET = 2000; // SOQL OFFSET cap — use cursor beyond this

    public class QueryConfig {
        public String objectApiName;
        public List<String> selectFields;
        public Date dateFrom;
        public Date dateTo;
        public Id ownerId;
        public String recordTypeDeveloperName;
        public String statusValue;
        public Id lastIdCursor; // cursor-based pagination anchor — avoids OFFSET
        public Integer batchSize;

        public QueryConfig() {
            this.batchSize = DEFAULT_CHUNK_SIZE;
        }
    }

    // Compound indexed filter: CreatedDate anchors the seek, OwnerId narrows it.
    // ORDER BY Id enables cursor-based pagination via queryNextPage().
    public static List<Account> queryByDateRangeAndOwner(QueryConfig config) {
        if (Limits.getQueries() >= Limits.getLimitQueries() - QUERY_GOVERNOR_BUFFER) {
            return new List<Account>();
        }

        return [
            SELECT Id, Name, OwnerId, CreatedDate, RecordTypeId
            FROM Account
            WHERE CreatedDate >= :config.dateFrom
              AND CreatedDate <= :config.dateTo
              AND OwnerId = :config.ownerId
            ORDER BY Id ASC
            LIMIT :config.batchSize
        ];
    }

    // Id > lastId seeks on the always-indexed Id column — O(1) per page vs OFFSET's O(n²).
    // Pass null lastIdCursor for the first page.
    public static List<Account> queryNextPage(QueryConfig config) {
        if (Limits.getQueries() >= Limits.getLimitQueries() - QUERY_GOVERNOR_BUFFER) {
            return new List<Account>();
        }

        if (config.lastIdCursor == null) {
            return [
                SELECT Id, Name, OwnerId, CreatedDate, RecordTypeId
                FROM Account
                WHERE CreatedDate >= :config.dateFrom
                  AND CreatedDate <= :config.dateTo
                ORDER BY Id ASC
                LIMIT :config.batchSize
            ];
        }

        return [
            SELECT Id, Name, OwnerId, CreatedDate, RecordTypeId
            FROM Account
            WHERE CreatedDate >= :config.dateFrom
              AND CreatedDate <= :config.dateTo
              AND Id > :config.lastIdCursor
            ORDER BY Id ASC
            LIMIT :config.batchSize
        ];
    }

    // Bind Set<Id> directly rather than using IN (SELECT ...) — inner subquery times out
    // on LDV parent objects when it returns > 1,000 Ids.
    public static List<Opportunity> queryOpportunitiesBySemiJoin(
            Set<Id> accountIds, Date closeDateFrom) {

        if (Limits.getQueries() >= Limits.getLimitQueries() - QUERY_GOVERNOR_BUFFER) {
            return new List<Opportunity>();
        }

        return [
            SELECT Id, Name, Amount, CloseDate, AccountId, StageName, OwnerId
            FROM Opportunity
            WHERE AccountId IN :accountIds
              AND CloseDate >= :closeDateFrom
              AND IsDeleted = false
            ORDER BY Id ASC
            LIMIT 50000
        ];
    }

    public static List<SObject> queryWithDynamicFields(
            QueryConfig config, List<String> additionalFields) {

        if (Limits.getQueries() >= Limits.getLimitQueries() - QUERY_GOVERNOR_BUFFER) {
            return new List<SObject>();
        }

        Schema.SObjectType objType = Schema.getGlobalDescribe().get(config.objectApiName);
        if (objType == null) return new List<SObject>();

        Schema.DescribeSObjectResult describeResult = objType.getDescribe();
        String safeObjectName = describeResult.getName(); // schema-validated name, not raw caller string
        Map<String, Schema.SObjectField> fieldMap = describeResult.fields.getMap();

        List<String> safeFields = new List<String>{ 'Id' };
        for (String f : additionalFields) {
            if (fieldMap.containsKey(f.toLowerCase())) {
                safeFields.add(fieldMap.get(f.toLowerCase()).getDescribe().getName());
            }
        }

        String soql = 'SELECT ' + String.join(safeFields, ', ')
            + ' FROM ' + safeObjectName
            + ' WHERE CreatedDate >= :dateFrom'
            + ' AND CreatedDate <= :dateTo'
            + ' ORDER BY Id ASC'
            + ' LIMIT :batchSize';

        // Local vars required — Database.query() binds from the immediate call scope.
        Date dateFrom = config.dateFrom;
        Date dateTo = config.dateTo;
        Integer batchSize = config.batchSize;

        return Database.query(soql);
    }

    @TestVisible
    private static Boolean isNonSelectiveFilterSet(
            Boolean hasDateFilter,
            Boolean hasOwnerFilter,
            Boolean hasRecordTypeFilter) {

        return !hasDateFilter && !hasOwnerFilter && !hasRecordTypeFilter;
    }

    public static Id extractNextCursor(List<SObject> results) {
        if (results == null || results.isEmpty()) return null;
        return results.get(results.size() - 1).Id;
    }
}
