/**
 * @description Data partitioning strategies for LDV batch operations.
 *              Breaks 100M+ record datasets into governor-safe chunks by date range or owner.
 *              Chunked DML uses partial success mode so individual record failures don't abort the batch.
 * @author Subi Devasia
 * @github github.com/subidevasia/ldv-soql-patterns
 */
public with sharing class DataPartitioningHelper {

    private static final Integer DEFAULT_DATE_CHUNK_DAYS = 30;
    private static final Integer DEFAULT_DML_CHUNK_SIZE  = 200;
    private static final Integer MAX_DML_CHUNK_SIZE      = 2000;
    // 70% of remaining DML rows — leaves headroom for trigger-invoked DML downstream.
    private static final Decimal DML_HEADROOM_FACTOR     = 0.70;

    public class Partition {
        public String  partitionKey;
        public Date    dateFrom;
        public Date    dateTo;
        public Set<Id> ownerIds;
        public Set<Id> recordTypeIds;
        public Integer estimatedRecordCount;

        public Partition(String partitionKey) {
            this.partitionKey         = partitionKey;
            this.ownerIds             = new Set<Id>();
            this.recordTypeIds        = new Set<Id>();
            this.estimatedRecordCount = 0;
        }
    }

    public class DmlChunkResult {
        public Integer totalAttempted;
        public Integer totalSucceeded;
        public Integer totalFailed;
        public List<Id> failedIds;
        public List<Database.SaveResult> allResults;

        public DmlChunkResult() {
            this.totalAttempted = 0;
            this.totalSucceeded = 0;
            this.totalFailed    = 0;
            this.failedIds      = new List<Id>();
            this.allResults     = new List<Database.SaveResult>();
        }

        public void absorb(List<Database.SaveResult> chunkResults, List<SObject> chunkRecords) {
            allResults.addAll(chunkResults);
            for (Integer i = 0; i < chunkResults.size(); i++) {
                totalAttempted++;
                if (chunkResults.get(i).isSuccess()) {
                    totalSucceeded++;
                } else {
                    totalFailed++;
                    failedIds.add(chunkRecords.get(i).Id);
                }
            }
        }
    }

    // 30-day default: on the 100M+ Account table, 30-day windows consistently land
    // under the 10% selectivity threshold. Tune down for denser objects.
    public static List<Partition> buildDatePartitions(
            Date startDate, Date endDate, Integer chunkDays) {

        List<Partition> partitions = new List<Partition>();
        Integer days = chunkDays > 0 ? chunkDays : DEFAULT_DATE_CHUNK_DAYS;
        Date cursor  = startDate;
        Integer idx  = 1;

        while (cursor <= endDate) {
            Date chunkEnd = cursor.addDays(days - 1);
            if (chunkEnd > endDate) chunkEnd = endDate;

            Partition p = new Partition('DATE_' + idx + '__' + cursor + '__' + chunkEnd);
            p.dateFrom  = cursor;
            p.dateTo    = chunkEnd;
            partitions.add(p);

            cursor = chunkEnd.addDays(1);
            idx++;
        }

        return partitions;
    }

    public static List<Partition> buildOwnerPartitions(
            List<Id> ownerIds, Integer ownersPerPartition) {

        List<Partition> partitions = new List<Partition>();
        Integer groupSize = ownersPerPartition > 0 ? ownersPerPartition : 10;
        Integer idx       = 1;
        List<Id> buffer   = new List<Id>();

        for (Id ownerId : ownerIds) {
            buffer.add(ownerId);
            if (buffer.size() == groupSize) {
                Partition p = new Partition('OWNER_GROUP_' + idx);
                p.ownerIds.addAll(buffer);
                partitions.add(p);
                buffer.clear();
                idx++;
            }
        }

        if (!buffer.isEmpty()) {
            Partition p = new Partition('OWNER_GROUP_' + idx);
            p.ownerIds.addAll(buffer);
            partitions.add(p);
        }

        return partitions;
    }

    public static DmlChunkResult chunkedUpdate(List<SObject> records, Integer chunkSize) {
        DmlChunkResult result = new DmlChunkResult();
        Integer size = sanitizeChunkSize(chunkSize);
        Integer i    = 0;

        while (i < records.size()) {
            Integer stopIdx       = Math.min(i + size, records.size());
            List<SObject> chunk   = new List<SObject>();
            for (Integer j = i; j < stopIdx; j++) chunk.add(records.get(j));
            result.absorb(Database.update(chunk, false), chunk);
            i = stopIdx;
        }

        return result;
    }

    public static DmlChunkResult chunkedInsert(List<SObject> records, Integer chunkSize) {
        DmlChunkResult result = new DmlChunkResult();
        Integer size = sanitizeChunkSize(chunkSize);
        Integer i    = 0;

        while (i < records.size()) {
            Integer stopIdx       = Math.min(i + size, records.size());
            List<SObject> chunk   = new List<SObject>();
            for (Integer j = i; j < stopIdx; j++) chunk.add(records.get(j));
            result.absorb(Database.insert(chunk, false), chunk);
            i = stopIdx;
        }

        return result;
    }

    @TestVisible
    private static List<List<Partition>> packPartitions(
            List<Partition> partitions, Integer maxRowsPerGroup) {

        List<List<Partition>> groups = new List<List<Partition>>();
        List<Partition> current      = new List<Partition>();
        Integer runningCount         = 0;

        for (Partition p : partitions) {
            Integer estimate = p.estimatedRecordCount != null ? p.estimatedRecordCount : 0;

            if (!current.isEmpty() && runningCount + estimate > maxRowsPerGroup) {
                groups.add(current);
                current      = new List<Partition>();
                runningCount = 0;
            }

            current.add(p);
            runningCount += estimate;
        }

        if (!current.isEmpty()) groups.add(current);

        return groups;
    }

    @TestVisible
    private static Integer calculateOptimalChunkSize() {
        Integer remainingRows       = Limits.getLimitDmlRows() - Limits.getDmlRows();
        Integer remainingStatements = Limits.getLimitDmlStatements() - Limits.getDmlStatements();

        if (remainingStatements <= 0 || remainingRows <= 0) return 0;

        // DML_HEADROOM_FACTOR reserves budget for trigger-fired DML on updated records.
        Integer conservativeRows = (Integer)(remainingRows * DML_HEADROOM_FACTOR);
        Integer rowsPerStatement = conservativeRows / remainingStatements;

        return Math.min(Math.max(rowsPerStatement, 1), MAX_DML_CHUNK_SIZE);
    }

    @TestVisible
    private static Integer sanitizeChunkSize(Integer requested) {
        if (requested > 0 && requested <= MAX_DML_CHUNK_SIZE) return requested;
        return DEFAULT_DML_CHUNK_SIZE;
    }
}
