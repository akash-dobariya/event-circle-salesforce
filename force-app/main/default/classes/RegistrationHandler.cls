/**
 * RegistrationHandler.cls
 * ───────────────────────
 * Handler class for RegistrationTrigger.
 *
 * Uses `without sharing` so background trigger automation (seat decrements,
 * deferred Lead conversion on VIP approval, Opportunity stage updates) succeeds
 * regardless of the Approver profile's object/OWD sharing restrictions.
 *
 * HANDLED SCENARIOS
 *   after insert — Status = 'Confirmed' → decrement Remaining_Seats__c by 1.
 *   after update — Status changed TO 'Approved' →
 *                    a) Convert matching Open Lead -> Contact + Account (if Contact__c is null)
 *                    b) Link Contact__c on Registration__c
 *                    c) Decrement Remaining_Seats__c by 1
 *                    d) Update related Opportunity to 'Closed Won' (and link AccountId)
 *                  Status changed TO 'Rejected' →
 *                    a) Keep Lead Open (do NOT convert)
 *                    b) Update related Opportunity to 'Closed Lost'
 */
public without sharing class RegistrationHandler {

    @TestVisible
    public static Boolean bypassTrigger = false;
    private static Boolean hasRun = false;

    // ═══════════════════════════════════════
    // AFTER INSERT
    // ═══════════════════════════════════════
    public static void handleAfterInsert(List<Registration__c> newRegs) {
        if (bypassTrigger) return;
        if (hasRun) return;
        hasRun = true;

        Map<Id, Integer> eventConfirmedCount = new Map<Id, Integer>();

        for (Registration__c reg : newRegs) {
            if (reg.Status__c == 'Confirmed' && reg.Event__c != null) {
                Integer current = eventConfirmedCount.containsKey(reg.Event__c)
                    ? eventConfirmedCount.get(reg.Event__c)
                    : 0;
                eventConfirmedCount.put(reg.Event__c, current + 1);
            }
        }

        if (eventConfirmedCount.isEmpty()) {
            hasRun = false;
            return;
        }

        List<Event__c> eventsToUpdate = [
            SELECT Id, Remaining_Seats__c
            FROM   Event__c
            WHERE  Id IN :eventConfirmedCount.keySet()
            FOR UPDATE
        ];

        for (Event__c evt : eventsToUpdate) {
            Integer count = eventConfirmedCount.get(evt.Id);
            Decimal currentSeats = (evt.Remaining_Seats__c != null) ? evt.Remaining_Seats__c : 0;
            evt.Remaining_Seats__c = currentSeats - count;
        }

        if (!eventsToUpdate.isEmpty()) {
            update eventsToUpdate;
        }

        hasRun = false;
    }

    // ═══════════════════════════════════════
    // AFTER UPDATE
    // ═══════════════════════════════════════
    public static void handleAfterUpdate(
        List<Registration__c> newRegs,
        Map<Id, Registration__c> oldMap
    ) {
        if (bypassTrigger) return;
        if (hasRun) return;
        hasRun = true;

        Map<Id, Integer> eventApprovedCount = new Map<Id, Integer>();
        Set<Id> approvedOppIds = new Set<Id>();
        Set<Id> rejectedOppIds = new Set<Id>();
        List<Registration__c> approvedRegsNeedingContact = new List<Registration__c>();
        Set<String> lookupEmails = new Set<String>();

        for (Registration__c reg : newRegs) {
            Registration__c oldReg = oldMap.get(reg.Id);

            if (reg.Status__c == 'Approved' && oldReg.Status__c != 'Approved') {
                if (reg.Event__c != null) {
                    Integer current = eventApprovedCount.containsKey(reg.Event__c)
                        ? eventApprovedCount.get(reg.Event__c)
                        : 0;
                    eventApprovedCount.put(reg.Event__c, current + 1);
                }

                if (reg.Opportunity__c != null) {
                    approvedOppIds.add(reg.Opportunity__c);
                }

                if (reg.Contact__c == null && String.isNotBlank(reg.Email_ID__c)) {
                    approvedRegsNeedingContact.add(reg);
                    lookupEmails.add(reg.Email_ID__c.toLowerCase());
                }
            } else if (reg.Status__c == 'Rejected' && oldReg.Status__c != 'Rejected') {
                // Lead stays Open on rejection; mark Opportunity Closed Lost
                if (reg.Opportunity__c != null) {
                    rejectedOppIds.add(reg.Opportunity__c);
                }
            }
        }

        if (eventApprovedCount.isEmpty() && approvedOppIds.isEmpty() &&
            rejectedOppIds.isEmpty() && approvedRegsNeedingContact.isEmpty()) {
            hasRun = false;
            return;
        }

        // ── 1. Deferred Lead conversion for newly Approved VIP registrations ──
        Map<Id, Id> oppIdToAccountId = new Map<Id, Id>();
        List<Registration__c> regsToUpdate = new List<Registration__c>();

        if (!approvedRegsNeedingContact.isEmpty()) {
            Map<String, Contact> emailToContact = new Map<String, Contact>();
            for (Contact con : [
                SELECT Id, AccountId, Email
                FROM   Contact
                WHERE  Email IN :lookupEmails
            ]) {
                if (String.isNotBlank(con.Email)) {
                    emailToContact.put(con.Email.toLowerCase(), con);
                }
            }

            Map<String, Lead> emailToOpenLead = new Map<String, Lead>();
            for (Lead ld : [
                SELECT Id, Email
                FROM   Lead
                WHERE  Email IN :lookupEmails
                AND    IsConverted = false
            ]) {
                if (String.isNotBlank(ld.Email)) {
                    emailToOpenLead.put(ld.Email.toLowerCase(), ld);
                }
            }

            String convertedStatusLabel = [
                SELECT MasterLabel
                FROM   LeadStatus
                WHERE  IsConverted = true
                LIMIT  1
            ].MasterLabel;

            List<Database.LeadConvert> leadConverts = new List<Database.LeadConvert>();
            List<Registration__c> regsConvertingLead = new List<Registration__c>();

            for (Registration__c reg : approvedRegsNeedingContact) {
                String emailKey = reg.Email_ID__c.toLowerCase();
                if (emailToContact.containsKey(emailKey)) {
                    Contact con = emailToContact.get(emailKey);
                    regsToUpdate.add(new Registration__c(
                        Id = reg.Id,
                        Contact__c = con.Id
                    ));
                    if (reg.Opportunity__c != null && con.AccountId != null) {
                        oppIdToAccountId.put(reg.Opportunity__c, con.AccountId);
                    }
                } else if (emailToOpenLead.containsKey(emailKey)) {
                    Lead ld = emailToOpenLead.get(emailKey);
                    Database.LeadConvert lc = new Database.LeadConvert();
                    lc.setLeadId(ld.Id);
                    lc.setDoNotCreateOpportunity(true);
                    lc.setConvertedStatus(convertedStatusLabel);
                    lc.setBypassAccountDedupeCheck(true);
                    lc.setBypassContactDedupeCheck(true);
                    leadConverts.add(lc);
                    regsConvertingLead.add(reg);
                }
            }

            if (!leadConverts.isEmpty()) {
                List<Database.LeadConvertResult> results = Database.convertLead(leadConverts);
                for (Integer i = 0; i < results.size(); i++) {
                    Database.LeadConvertResult res = results[i];
                    if (res.isSuccess()) {
                        Registration__c reg = regsConvertingLead[i];
                        regsToUpdate.add(new Registration__c(
                            Id = reg.Id,
                            Contact__c = res.getContactId()
                        ));
                        if (reg.Opportunity__c != null && res.getAccountId() != null) {
                            oppIdToAccountId.put(reg.Opportunity__c, res.getAccountId());
                        }
                    }
                }
            }
        }

        // ── 2. Query & lock Events ──
        List<Event__c> eventsToUpdate = new List<Event__c>();
        if (!eventApprovedCount.isEmpty()) {
            eventsToUpdate = [
                SELECT Id, Remaining_Seats__c
                FROM   Event__c
                WHERE  Id IN :eventApprovedCount.keySet()
                FOR UPDATE
            ];
            for (Event__c evt : eventsToUpdate) {
                Integer count = eventApprovedCount.get(evt.Id);
                Decimal currentSeats = (evt.Remaining_Seats__c != null) ? evt.Remaining_Seats__c : 0;
                evt.Remaining_Seats__c = currentSeats - count;
            }
        }

        // ── 3. Query & update Opportunities ──
        Set<Id> allOppIds = new Set<Id>();
        allOppIds.addAll(approvedOppIds);
        allOppIds.addAll(rejectedOppIds);

        List<Opportunity> oppsToUpdate = new List<Opportunity>();
        if (!allOppIds.isEmpty()) {
            oppsToUpdate = [
                SELECT Id, StageName, AccountId
                FROM   Opportunity
                WHERE  Id IN :allOppIds
            ];
            for (Opportunity opp : oppsToUpdate) {
                if (approvedOppIds.contains(opp.Id)) {
                    opp.StageName = 'Closed Won';
                    if (opp.AccountId == null && oppIdToAccountId.containsKey(opp.Id)) {
                        opp.AccountId = oppIdToAccountId.get(opp.Id);
                    }
                } else if (rejectedOppIds.contains(opp.Id)) {
                    opp.StageName = 'Closed Lost';
                }
            }
        }

        // ── 4. Bulk DML ──
        if (!eventsToUpdate.isEmpty()) {
            update eventsToUpdate;
        }
        if (!oppsToUpdate.isEmpty()) {
            update oppsToUpdate;
        }
        if (!regsToUpdate.isEmpty()) {
            update regsToUpdate;
        }

        hasRun = false;
    }
}
