/**
 * RegistrationTrigger.trigger
 * ───────────────────────────
 * Single trigger on Registration__c — follows the "one trigger per object" pattern.
 *
 * ALL logic is delegated to RegistrationHandler so this file stays minimal.
 * We listen on after insert and after update because:
 *   • after insert — when a new registration is 'Confirmed', decrement seats.
 *   • after update — when a registration is changed to 'Approved' (e.g. via
 *                     an approval process), decrement seats & update the Opp.
 *
 * The handler uses a static boolean recursion guard to prevent re-entrant
 * invocations (e.g., the DML on Event__c or Opportunity could chain triggers
 * that circle back here).
 */
trigger RegistrationTrigger on Registration__c (after insert, after update) {

    // Delegate to the handler — it decides what to do based on context
    if (Trigger.isAfter && Trigger.isInsert) {
        RegistrationHandler.handleAfterInsert(Trigger.new);
    }

    if (Trigger.isAfter && Trigger.isUpdate) {
        RegistrationHandler.handleAfterUpdate(Trigger.new, Trigger.oldMap);
    }
}
