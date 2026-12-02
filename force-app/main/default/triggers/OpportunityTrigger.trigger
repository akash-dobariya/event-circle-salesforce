/**
 * OpportunityTrigger.trigger
 * ──────────────────────────
 * Single trigger on Opportunity for Event Circle registrations.
 * Delegates all logic to OpportunityRegistrationHandler.
 */
trigger OpportunityTrigger on Opportunity (before update, after insert, after update) {

    if (Trigger.isBefore && Trigger.isUpdate) {
        OpportunityRegistrationHandler.handleBeforeUpdate(Trigger.new, Trigger.oldMap);
    }

    if (Trigger.isAfter && Trigger.isInsert) {
        OpportunityRegistrationHandler.handleAfterInsert(Trigger.new);
    }

    if (Trigger.isAfter && Trigger.isUpdate) {
        OpportunityRegistrationHandler.handleAfterUpdate(Trigger.new, Trigger.oldMap);
    }
}
