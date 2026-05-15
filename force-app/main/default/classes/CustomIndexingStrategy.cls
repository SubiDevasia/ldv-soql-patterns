/**
 * @description Custom index eligibility analysis for LDV objects.
 *              Standard index threshold: < 10% selectivity. Custom index threshold: < 30%.
 *              Exceeding either causes the optimizer to skip the index entirely.
 *              Custom indexes require a Salesforce Support case to provision.
 * @author Subi Devasia
 * @github github.com/subidevasia/ldv-soql-patterns
 */
public with sharing class CustomIndexingStrategy {

    private static final Decimal STANDARD_INDEX_MAX_SELECTIVITY_PCT = 10.0;
    private static final Decimal CUSTOM_INDEX_MAX_SELECTIVITY_PCT   = 30.0;

    // Salesforce auto-indexes these on every object — no Support case needed.
    @TestVisible
    private static final Set<String> ALWAYS_INDEXED_FIELDS = new Set<String>{
        'id', 'ownerid', 'createddate', 'lastmodifieddate',
        'recordtypeid', 'masterrecordid', 'isdeleted'
    };

    public class IndexEligibilityResult {
        public String fieldApiName;
        public Boolean isEligible;
        public Boolean alreadyIndexed;
        public String indexType; // 'standard-always', 'external-id', 'unique', 'custom', 'none'
        public String rationale;
        public Decimal estimatedSelectivityPct;

        public IndexEligibilityResult(String fieldApiName) {
            this.fieldApiName   = fieldApiName;
            this.isEligible     = false;
            this.alreadyIndexed = false;
        }
    }

    // selectivityPct = (rows matching filter / total rows) * 100.
    // Must be caller-provided from a COUNT() pre-query — Apex cannot compute cardinality directly.
    public static IndexEligibilityResult analyzeFieldEligibility(
            String objectApiName,
            String fieldApiName,
            Decimal selectivityPct,
            Long totalRecordCount) {

        IndexEligibilityResult result = new IndexEligibilityResult(fieldApiName);
        result.estimatedSelectivityPct = selectivityPct;

        if (ALWAYS_INDEXED_FIELDS.contains(fieldApiName.toLowerCase())) {
            result.alreadyIndexed = true;
            result.indexType  = 'standard-always';
            result.rationale  = fieldApiName + ' is always indexed by Salesforce. No action needed.';
            return result;
        }

        Schema.SObjectType objType = Schema.getGlobalDescribe().get(objectApiName);
        if (objType == null) {
            result.rationale = 'Object ' + objectApiName + ' not found in schema.';
            return result;
        }

        Schema.SObjectField field = objType.getDescribe().fields.getMap().get(fieldApiName.toLowerCase());
        if (field == null) {
            result.rationale = 'Field ' + fieldApiName + ' not found on ' + objectApiName + '.';
            return result;
        }

        Schema.DescribeFieldResult dfr = field.getDescribe();

        // Boolean max 2 distinct values → ≥50% selectivity floor — index always bypassed.
        if (dfr.getType() == Schema.DisplayType.Boolean) {
            result.indexType = 'none';
            result.rationale = 'Boolean fields carry ≥50% selectivity. Index always bypassed by optimizer.';
            return result;
        }

        // Formula fields have no physical storage — not indexable in Salesforce.
        if (dfr.isCalculated()) {
            result.indexType = 'none';
            result.rationale = 'Formula fields are not indexable. Index the source field(s) instead.';
            return result;
        }

        // Picklist cardinality: avg selectivity = 100 / distinctValues. Reject if avg > 30%.
        if (dfr.getType() == Schema.DisplayType.Picklist && totalRecordCount > 100000) {
            List<Schema.PicklistEntry> entries = dfr.getPicklistValues();
            if (!entries.isEmpty()) {
                Decimal avgSelectivity = (Decimal) 100 / entries.size();
                if (avgSelectivity > CUSTOM_INDEX_MAX_SELECTIVITY_PCT) {
                    result.indexType = 'none';
                    result.rationale = 'Picklist has ' + entries.size() + ' values → avg selectivity '
                        + avgSelectivity.setScale(1) + '% exceeds 30% threshold.';
                    return result;
                }
            }
        }

        if (dfr.isExternalId()) {
            result.alreadyIndexed = true;
            result.indexType = 'external-id';
            result.rationale = fieldApiName + ' is an External ID — already indexed.';
            return result;
        }

        if (dfr.isUnique()) {
            result.alreadyIndexed = true;
            result.indexType = 'unique';
            result.rationale = fieldApiName + ' has a unique constraint — already indexed.';
            return result;
        }

        if (selectivityPct <= STANDARD_INDEX_MAX_SELECTIVITY_PCT) {
            result.isEligible = true;
            result.indexType  = 'custom';
            result.rationale  = 'Selectivity ' + selectivityPct + '% within 10% threshold. Strong candidate — open Support case.';
        } else if (selectivityPct <= CUSTOM_INDEX_MAX_SELECTIVITY_PCT) {
            result.isEligible = true;
            result.indexType  = 'custom';
            result.rationale  = 'Selectivity ' + selectivityPct + '% qualifies for custom index (≤30%) '
                + 'but only activates in compound filters with a more selective leading field.';
        } else {
            result.indexType = 'none';
            result.rationale = 'Selectivity ' + selectivityPct + '% exceeds 30% — optimizer bypasses this index. '
                + 'Use data partitioning or a composite filter instead.';
        }

        return result;
    }

    // Most selective field (lowest %) should lead the WHERE clause — Salesforce evaluates
    // compound filters left-to-right after the primary index resolves.
    public static List<String> rankFiltersForOptimalOrdering(
            Map<String, Decimal> fieldToSelectivityPct) {

        List<String> fields = new List<String>(fieldToSelectivityPct.keySet());

        for (Integer i = 1; i < fields.size(); i++) {
            String key    = fields.get(i);
            Decimal keyVal = fieldToSelectivityPct.get(key);
            Integer j     = i - 1;
            while (j >= 0 && fieldToSelectivityPct.get(fields.get(j)) > keyVal) {
                fields.set(j + 1, fields.get(j));
                j--;
            }
            fields.set(j + 1, key);
        }

        return fields;
    }

    // Note: custom indexes provisioned via Support are not detectable through Apex Schema.
    // This method surfaces only standard-always, external-id, and unique index signals.
    public static Map<String, String> describeIndexedFields(String objectApiName) {
        Map<String, String> indexedFields = new Map<String, String>();

        Schema.SObjectType objType = Schema.getGlobalDescribe().get(objectApiName);
        if (objType == null) return indexedFields;

        Map<String, Schema.SObjectField> fieldMap = objType.getDescribe().fields.getMap();

        for (String fieldName : fieldMap.keySet()) {
            Schema.DescribeFieldResult dfr = fieldMap.get(fieldName).getDescribe();
            String canonicalName = dfr.getName();

            if (ALWAYS_INDEXED_FIELDS.contains(fieldName)) {
                indexedFields.put(canonicalName, 'standard-always');
            } else if (dfr.isExternalId()) {
                indexedFields.put(canonicalName, 'external-id');
            } else if (dfr.isUnique()) {
                indexedFields.put(canonicalName, 'unique');
            }
        }

        return indexedFields;
    }
}
