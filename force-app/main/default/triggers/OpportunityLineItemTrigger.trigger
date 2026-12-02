/**
 * OpportunityLineItemTrigger.trigger
 * ──────────────────────────────────
 * Prevents manual bookings on full Event Products (replaces Block_When_Full).
 */
trigger OpportunityLineItemTrigger on OpportunityLineItem (before insert) {
    if (Trigger.isBefore && Trigger.isInsert) {
        OpportunityRegistrationHandler.guardCapacityOnLineItems(Trigger.new);
    }
}
