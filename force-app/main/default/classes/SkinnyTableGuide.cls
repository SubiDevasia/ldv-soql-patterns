/**
 * @description Field-set evaluation for Salesforce Skinny Table provisioning requests.
 *              Skinny tables are Support-provisioned denormalized read views (≤100 fields,
 *              single object). No formula, encrypted, long-text, or cross-object fields.
 *              Requires Premier/Signature Support plan and a Salesforce Support case.
 * @author Subi Devasia
 * @github github.com/subidevasia/ldv-soql-patterns
 */
public with sharing class SkinnyTableGuide {

    private static final Integer MAX_SKINNY_TABLE_FIELDS = 100;

    // LongTextArea resolves to DisplayType.TextArea in Apex Schema — not DisplayType.LongTextArea.
    @TestVisible
    private static final Set<Schema.DisplayType> INELIGIBLE_FIELD_TYPES = new Set<Schema.DisplayType>{
        Schema.DisplayType.TextArea,
        Schema.DisplayType.EncryptedString,
        Schema.DisplayType.Base64
    };

    public class SkinnyTablePlan {
        public String objectApiName;
        public List<String> eligibleFields;
        public List<String> ineligibleFields;
        public Map<String, String> ineligibleReasons;
        public Boolean exceedsFieldLimit;
        public String supportCaseGuidance;

        public SkinnyTablePlan(String objectApiName) {
            this.objectApiName     = objectApiName;
            this.eligibleFields    = new List<String>();
            this.ineligibleFields  = new List<String>();
            this.ineligibleReasons = new Map<String, String>();
            this.exceedsFieldLimit = false;
        }
    }

    public static SkinnyTablePlan evaluateFieldSet(
            String objectApiName, List<String> proposedFields) {

        SkinnyTablePlan plan = new SkinnyTablePlan(objectApiName);

        Schema.SObjectType objType = Schema.getGlobalDescribe().get(objectApiName);
        if (objType == null) {
            plan.supportCaseGuidance = 'Object ' + objectApiName + ' not found. Verify API name before opening a Support case.';
            return plan;
        }

        Map<String, Schema.SObjectField> fieldMap = objType.getDescribe().fields.getMap();

        for (String fieldName : proposedFields) {
            Schema.SObjectField field = fieldMap.get(fieldName.toLowerCase());

            if (field == null) {
                plan.ineligibleFields.add(fieldName);
                plan.ineligibleReasons.put(fieldName, 'Field does not exist on ' + objectApiName + '.');
                continue;
            }

            Schema.DescribeFieldResult dfr = field.getDescribe();
            String canonicalName = dfr.getName();

            if (dfr.isCalculated()) {
                plan.ineligibleFields.add(canonicalName);
                plan.ineligibleReasons.put(canonicalName, 'Formula fields not supported — skinny table stores base column data only.');
                continue;
            }

            if (INELIGIBLE_FIELD_TYPES.contains(dfr.getType())) {
                plan.ineligibleFields.add(canonicalName);
                plan.ineligibleReasons.put(canonicalName, dfr.getType() + ' fields are not supported in skinny tables.');
                continue;
            }

            // Reference (lookup) fields store the FK Id — eligible. Parent field traversals are not.
            plan.eligibleFields.add(canonicalName);
        }

        if (plan.eligibleFields.size() > MAX_SKINNY_TABLE_FIELDS) {
            plan.exceedsFieldLimit = true;
        }

        plan.supportCaseGuidance = buildSupportCaseGuidance(plan);
        return plan;
    }

    public static List<String> identifyHighValueCandidates(String objectApiName) {
        List<String> candidates = new List<String>();

        Schema.SObjectType objType = Schema.getGlobalDescribe().get(objectApiName);
        if (objType == null) return candidates;

        Map<String, Schema.SObjectField> fieldMap = objType.getDescribe().fields.getMap();

        for (String fieldName : fieldMap.keySet()) {
            Schema.DescribeFieldResult dfr = fieldMap.get(fieldName).getDescribe();

            if (dfr.isCalculated()) continue;
            if (INELIGIBLE_FIELD_TYPES.contains(dfr.getType())) continue;

            Schema.DisplayType dtype = dfr.getType();

            if (dtype == Schema.DisplayType.Id
                    || dtype == Schema.DisplayType.Reference
                    || dtype == Schema.DisplayType.Date
                    || dtype == Schema.DisplayType.DateTime
                    || dtype == Schema.DisplayType.Picklist
                    || dtype == Schema.DisplayType.Currency
                    || dtype == Schema.DisplayType.Double
                    || dtype == Schema.DisplayType.Integer
                    || dtype == Schema.DisplayType.Long
                    || dtype == Schema.DisplayType.Boolean
                    || dtype == Schema.DisplayType.Percent
                    || (dtype == Schema.DisplayType.String && dfr.getLength() <= 255)) {
                candidates.add(dfr.getName());
            }
        }

        return candidates;
    }

    public static Integer remainingFieldBudget(List<String> currentFieldList) {
        return Math.max(0, MAX_SKINNY_TABLE_FIELDS - currentFieldList.size());
    }

    @TestVisible
    private static String buildSupportCaseGuidance(SkinnyTablePlan plan) {
        List<String> lines = new List<String>();
        lines.add('Skinny table request for ' + plan.objectApiName + ':');
        lines.add('  Eligible: ' + plan.eligibleFields.size() + ' fields | Ineligible: ' + plan.ineligibleFields.size() + ' fields');
        lines.add('Steps:');
        lines.add('  1. Open Salesforce Support case (Premier/Signature required).');
        lines.add('  2. Provide: Org ID, object API name, exact field list.');
        lines.add('  3. Schedule during low-traffic window — backfill holds a brief read-lock.');
        lines.add('  4. Validate query plans post-provisioning via EXPLAIN or Developer Console.');

        if (plan.exceedsFieldLimit) {
            lines.add('WARNING: ' + plan.eligibleFields.size() + ' eligible fields exceeds the 100-field cap. Trim before submitting.');
        }
        if (!plan.ineligibleFields.isEmpty()) {
            lines.add('Remove from request: ' + String.join(plan.ineligibleFields, ', '));
        }

        return String.join(lines, '\n');
    }
}
