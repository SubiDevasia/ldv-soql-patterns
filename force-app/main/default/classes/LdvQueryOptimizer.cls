/**
 * @description Runtime optimizer for LDV SOQL queries. Scores query selectivity,
 *              produces chunking strategies, and calculates heap-aware batch sizes.
 * @author Subi Devasia
 * @github github.com/subidevasia/ldv-soql-patterns
 */
public with sharing class LdvQueryOptimizer {

    private static final Integer BYTES_PER_RECORD_ESTIMATE          = 2000;
    private static final Integer HEAP_LIMIT_SYNC_BYTES              = 6000000;  // 6MB sync
    private static final Integer HEAP_LIMIT_ASYNC_BYTES             = 12000000; // 12MB async
    private static final Integer MAX_QUERY_ROWS                     = 50000;
    private static final Integer QUERY_GOVERNOR_BUFFER              = 5;
    // Production data showed seek degradation at ~120 days on 100M+ Account tables; 90 is the safe floor.
    private static final Integer DATE_RANGE_SELECTIVITY_FLOOR_DAYS  = 90;

    public class OptimizationResult {
        public Boolean isSelective;
        public Boolean requiresChunking;
        public Integer recommendedChunkDays;
        public Integer recommendedBatchSize;
        public List<String> warnings;
        public List<String> indexRecommendations;

        public OptimizationResult() {
            this.warnings             = new List<String>();
            this.indexRecommendations = new List<String>();
            this.isSelective          = false;
            this.requiresChunking     = false;
            this.recommendedChunkDays = 30;
            this.recommendedBatchSize = 10000;
        }
    }

    public class DateChunk {
        public Date startDate;
        public Date endDate;
        public Integer chunkIndex;

        public DateChunk(Date startDate, Date endDate, Integer chunkIndex) {
            this.startDate  = startDate;
            this.endDate    = endDate;
            this.chunkIndex = chunkIndex;
        }
    }

    // Selectivity scoring: date ≤90d = 1pt, OwnerId = 1pt, RecordTypeId = 1pt.
    // Score < 2 = likely non-selective → full-table scan risk.
    public static OptimizationResult analyzeQuery(
            String objectApiName,
            Date dateFrom,
            Date dateTo,
            Boolean hasOwnerFilter,
            Boolean hasRecordTypeFilter,
            Boolean isAsync) {

        OptimizationResult result = new OptimizationResult();

        Integer daySpan    = dateFrom.daysBetween(dateTo);
        Integer heapBudget = isAsync ? HEAP_LIMIT_ASYNC_BYTES : HEAP_LIMIT_SYNC_BYTES;
        Integer safeRows   = Math.min(
            MAX_QUERY_ROWS,
            (heapBudget - Limits.getHeapSize()) / BYTES_PER_RECORD_ESTIMATE
        );

        Integer selectivePoints = 0;
        if (daySpan <= DATE_RANGE_SELECTIVITY_FLOOR_DAYS) selectivePoints++;
        if (hasOwnerFilter)      selectivePoints++;
        if (hasRecordTypeFilter) selectivePoints++;

        result.isSelective          = selectivePoints >= 2;
        result.recommendedBatchSize = Math.max(1, Math.min(safeRows, 10000));

        if (!result.isSelective) {
            result.warnings.add(
                'Query scored ' + selectivePoints + '/3 selectivity points. '
                + 'Likely non-selective — risk of full-table scan on ' + objectApiName + '.'
            );
        }

        if (daySpan > DATE_RANGE_SELECTIVITY_FLOOR_DAYS) {
            result.requiresChunking = true;
            // >365d: 30-day chunks keep index seeks tight. <365d: 14-day balances throughput vs seek.
            result.recommendedChunkDays = daySpan > 365 ? 30 : 14;
            result.warnings.add(
                'Date span of ' + daySpan + ' days exceeds selectivity floor. '
                + 'Chunk into ' + result.recommendedChunkDays + '-day windows.'
            );
        }

        if (!hasOwnerFilter) {
            result.indexRecommendations.add('OwnerId — always indexed; effective for owner-scoped workloads.');
        }
        if (!hasRecordTypeFilter) {
            result.indexRecommendations.add('RecordTypeId — high-cardinality discriminator on polymorphic objects.');
        }

        return result;
    }

    public static List<DateChunk> buildDateChunks(
            Date startDate, Date endDate, Integer chunkDays) {

        List<DateChunk> chunks = new List<DateChunk>();
        Date cursor = startDate;
        Integer idx = 0;

        while (cursor <= endDate) {
            Date chunkEnd = cursor.addDays(chunkDays - 1);
            if (chunkEnd > endDate) chunkEnd = endDate;

            chunks.add(new DateChunk(cursor, chunkEnd, idx++));
            cursor = chunkEnd.addDays(1);
        }

        return chunks;
    }

    @TestVisible
    private static Integer calculateSafeBatchSize(Boolean isAsync, Integer bytesPerRecord) {
        Integer heapLimit     = isAsync ? HEAP_LIMIT_ASYNC_BYTES : HEAP_LIMIT_SYNC_BYTES;
        Integer heapRemaining = Math.max(0, heapLimit - Limits.getHeapSize());
        Integer safeBytes     = Math.max(1, bytesPerRecord);

        Integer rowsFromHeap  = heapRemaining / safeBytes;
        Integer rowsFromLimit = Limits.getLimitQueryRows() - Limits.getQueryRows();

        return Math.max(1, Math.min(Math.min(rowsFromHeap, rowsFromLimit), MAX_QUERY_ROWS));
    }

    @TestVisible
    private static Boolean hasIndexedWhereField(
            String objectApiName, List<String> whereFields) {

        // No Apex API exposes isIndexed() — match against known always-indexed field names.
        Set<String> alwaysIndexed = new Set<String>{
            'id', 'ownerid', 'createddate', 'lastmodifieddate', 'recordtypeid', 'masterrecordid'
        };

        Schema.SObjectType objType = Schema.getGlobalDescribe().get(objectApiName);
        if (objType == null) return false;

        Map<String, Schema.SObjectField> fieldMap = objType.getDescribe().fields.getMap();

        for (String fieldName : whereFields) {
            String lowerField = fieldName.toLowerCase();
            if (alwaysIndexed.contains(lowerField)) return true;

            Schema.SObjectField field = fieldMap.get(lowerField);
            if (field == null) continue;

            Schema.DescribeFieldResult dfr = field.getDescribe();
            if (dfr.isExternalId() || dfr.isUnique() || dfr.isIdLookup()) return true;
        }

        return false;
    }
}
