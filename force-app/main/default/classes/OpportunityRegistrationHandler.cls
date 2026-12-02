/**
 * OpportunityRegistrationHandler.cls
 * ──────────────────────────────────
 * Handler class for OpportunityTrigger (Event Registration lifecycle on Standard Objects).
 *
 * Uses `without sharing` so background trigger automation (Product2 seat counts,
 * deferred Lead conversion on VIP approval, Contact Roles, Quotes, and Orders)
 * succeeds regardless of the Approver profile's sharing restrictions.
 *
 * Only processes Opportunities where `Event_Product__c != null`.
 */
public without sharing class OpportunityRegistrationHandler {

    @TestVisible
    public static Boolean bypassTrigger = false;
    @TestVisible
    public static Boolean bypassLineItemGuard = false;
    private static Boolean hasRun = false;

    // ═══════════════════════════════════════
    // BEFORE UPDATE
    // ═══════════════════════════════════════
    /**
     * Syncs Opportunity StageName when VIP Approval updates Registration_Status__c,
     * avoiding an extra Opportunity DML statement in after update.
     */
    public static void handleBeforeUpdate(
        List<Opportunity> newOpps,
        Map<Id, Opportunity> oldMap
    ) {
        if (bypassTrigger) return;

        for (Opportunity opp : newOpps) {
            if (opp.Event_Product__c == null) continue;
            Opportunity oldOpp = oldMap.get(opp.Id);

            if (opp.Registration_Status__c == 'Approved' && oldOpp.Registration_Status__c != 'Approved') {
                opp.StageName = 'Closed Won';
            } else if (opp.Registration_Status__c == 'Rejected' && oldOpp.Registration_Status__c != 'Rejected') {
                opp.StageName = 'Closed Lost';
            }
        }
    }

    // ═══════════════════════════════════════
    // AFTER INSERT
    // ═══════════════════════════════════════
    /**
     * Decrements Remaining_Seats__c and increments Total_Registrations__c
     * on Product2 for newly inserted Confirmed event Opportunities.
     */
    public static void handleAfterInsert(List<Opportunity> newOpps) {
        if (bypassTrigger || hasRun) return;

        Map<Id, Integer> productConfirmedCount = new Map<Id, Integer>();
        for (Opportunity opp : newOpps) {
            if (opp.Event_Product__c != null && opp.Registration_Status__c == 'Confirmed') {
                incrementCount(productConfirmedCount, opp.Event_Product__c);
            }
        }

        if (productConfirmedCount.isEmpty()) return;

        hasRun = true;
        try {
            updateProductSeatCounts(productConfirmedCount);
        } finally {
            hasRun = false;
        }
    }

    // ═══════════════════════════════════════
    // AFTER UPDATE
    // ═══════════════════════════════════════
    /**
     * Handles VIP Approval / Rejection transitions:
     *   - Approved: Convert Lead -> Contact + Account, link AccountId & ContactRole,
     *     update Product2 seat counters, accept Quote, and create + activate Order.
     *   - Rejected: Keep Lead Open and mark Quote Denied.
     */
    public static void handleAfterUpdate(
        List<Opportunity> newOpps,
        Map<Id, Opportunity> oldMap
    ) {
        if (bypassTrigger || hasRun) return;

        Map<Id, Integer> productApprovedCount = new Map<Id, Integer>();
        List<Opportunity> approvedOpps = new List<Opportunity>();
        Set<Id> approvedOppIds = new Set<Id>();
        Set<Id> rejectedOppIds = new Set<Id>();
        Set<String> lookupEmails = new Set<String>();

        for (Opportunity opp : newOpps) {
            if (opp.Event_Product__c == null) continue;
            Opportunity oldOpp = oldMap.get(opp.Id);

            if (opp.Registration_Status__c == 'Approved' && oldOpp.Registration_Status__c != 'Approved') {
                incrementCount(productApprovedCount, opp.Event_Product__c);
                approvedOpps.add(opp);
                approvedOppIds.add(opp.Id);
                if (String.isNotBlank(opp.Email_ID__c)) {
                    lookupEmails.add(opp.Email_ID__c.toLowerCase());
                }
            } else if (opp.Registration_Status__c == 'Rejected' && oldOpp.Registration_Status__c != 'Rejected') {
                rejectedOppIds.add(opp.Id);
            }
        }

        if (approvedOpps.isEmpty() && rejectedOppIds.isEmpty()) return;

        hasRun = true;
        try {
            Map<Id, Id> oppIdToAccountId = new Map<Id, Id>();
            Map<Id, Id> oppIdToContactId = new Map<Id, Id>();

            if (!approvedOpps.isEmpty()) {
                resolveContactsAndConvertLeads(
                    approvedOpps,
                    lookupEmails,
                    oppIdToAccountId,
                    oppIdToContactId
                );
                linkApprovedOpportunities(approvedOpps, oppIdToAccountId, oppIdToContactId);
                updateProductSeatCounts(productApprovedCount);
                createOrdersForApprovedOpps(approvedOpps, approvedOppIds, oppIdToAccountId);
            }

            updateQuoteStatuses(approvedOppIds, rejectedOppIds);
        } finally {
            hasRun = false;
        }
    }

    // ═══════════════════════════════════════
    // HELPERS
    // ═══════════════════════════════════════
    private static void incrementCount(Map<Id, Integer> countMap, Id productId) {
        Integer current = countMap.containsKey(productId) ? countMap.get(productId) : 0;
        countMap.put(productId, current + 1);
    }

    private static void updateProductSeatCounts(Map<Id, Integer> productCounts) {
        if (productCounts.isEmpty()) return;

        List<Product2> productsToUpdate = [
            SELECT Id, Remaining_Seats__c, Total_Registrations__c
            FROM   Product2
            WHERE  Id IN :productCounts.keySet()
            FOR UPDATE
        ];

        for (Product2 prod : productsToUpdate) {
            Integer count = productCounts.get(prod.Id);
            Decimal currentRemaining = (prod.Remaining_Seats__c != null) ? prod.Remaining_Seats__c : 0;
            Decimal currentTotal = (prod.Total_Registrations__c != null) ? prod.Total_Registrations__c : 0;
            prod.Remaining_Seats__c     = currentRemaining - count;
            prod.Total_Registrations__c = currentTotal + count;
        }

        if (!productsToUpdate.isEmpty()) {
            update productsToUpdate;
        }
    }

    private static void resolveContactsAndConvertLeads(
        List<Opportunity> approvedOpps,
        Set<String> lookupEmails,
        Map<Id, Id> oppIdToAccountId,
        Map<Id, Id> oppIdToContactId
    ) {
        if (lookupEmails.isEmpty()) return;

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

        // Key by "email|productId" for exact per-event Lead match, with "email|" fallback
        Map<String, Lead> exactLeadMap = new Map<String, Lead>();
        Map<String, Lead> fallbackLeadMap = new Map<String, Lead>();
        for (Lead ld : [
            SELECT Id, Email, Event_Product__c
            FROM   Lead
            WHERE  Email IN :lookupEmails
            AND    IsConverted = false
        ]) {
            if (String.isBlank(ld.Email)) continue;
            String emailKey = ld.Email.toLowerCase();
            if (ld.Event_Product__c != null) {
                exactLeadMap.put(emailKey + '|' + ld.Event_Product__c, ld);
            } else if (!fallbackLeadMap.containsKey(emailKey)) {
                fallbackLeadMap.put(emailKey, ld);
            }
        }

        String convertedStatusLabel = [
            SELECT MasterLabel
            FROM   LeadStatus
            WHERE  IsConverted = true
            LIMIT  1
        ].MasterLabel;

        List<Database.LeadConvert> leadConverts = new List<Database.LeadConvert>();
        List<Opportunity> oppsConvertingLead = new List<Opportunity>();

        for (Opportunity opp : approvedOpps) {
            if (String.isBlank(opp.Email_ID__c)) continue;
            String emailKey = opp.Email_ID__c.toLowerCase();

            if (emailToContact.containsKey(emailKey)) {
                Contact con = emailToContact.get(emailKey);
                oppIdToContactId.put(opp.Id, con.Id);
                if (con.AccountId != null) {
                    oppIdToAccountId.put(opp.Id, con.AccountId);
                }
                continue;
            }

            Lead targetLead = exactLeadMap.get(emailKey + '|' + opp.Event_Product__c);
            if (targetLead == null) {
                targetLead = fallbackLeadMap.get(emailKey);
            }
            if (targetLead != null) {
                Database.LeadConvert lc = new Database.LeadConvert();
                lc.setLeadId(targetLead.Id);
                lc.setDoNotCreateOpportunity(true);
                lc.setConvertedStatus(convertedStatusLabel);
                lc.setBypassAccountDedupeCheck(true);
                lc.setBypassContactDedupeCheck(true);
                leadConverts.add(lc);
                oppsConvertingLead.add(opp);
            }
        }

        if (!leadConverts.isEmpty()) {
            List<Database.LeadConvertResult> results = Database.convertLead(leadConverts);
            for (Integer i = 0; i < results.size(); i++) {
                Database.LeadConvertResult res = results[i];
                if (res.isSuccess()) {
                    Opportunity opp = oppsConvertingLead[i];
                    if (res.getContactId() != null) {
                        oppIdToContactId.put(opp.Id, res.getContactId());
                    }
                    if (res.getAccountId() != null) {
                        oppIdToAccountId.put(opp.Id, res.getAccountId());
                    }
                }
            }
        }
    }

    private static void linkApprovedOpportunities(
        List<Opportunity> approvedOpps,
        Map<Id, Id> oppIdToAccountId,
        Map<Id, Id> oppIdToContactId
    ) {
        List<Opportunity> oppsToUpdate = new List<Opportunity>();
        Set<Id> approvedOppIds = new Set<Id>();

        for (Opportunity opp : approvedOpps) {
            approvedOppIds.add(opp.Id);
            if (opp.AccountId == null && oppIdToAccountId.containsKey(opp.Id)) {
                oppsToUpdate.add(new Opportunity(
                    Id        = opp.Id,
                    AccountId = oppIdToAccountId.get(opp.Id)
                ));
            }
        }

        if (!oppsToUpdate.isEmpty()) {
            update oppsToUpdate;
        }

        if (oppIdToContactId.isEmpty()) return;

        Set<Id> oppsWithPrimaryRole = new Set<Id>();
        for (OpportunityContactRole existingRole : [
            SELECT OpportunityId
            FROM   OpportunityContactRole
            WHERE  OpportunityId IN :approvedOppIds
            AND    ContactId IN :oppIdToContactId.values()
        ]) {
            oppsWithPrimaryRole.add(existingRole.OpportunityId);
        }

        List<OpportunityContactRole> rolesToInsert = new List<OpportunityContactRole>();
        for (Opportunity opp : approvedOpps) {
            if (!oppsWithPrimaryRole.contains(opp.Id) && oppIdToContactId.containsKey(opp.Id)) {
                rolesToInsert.add(new OpportunityContactRole(
                    OpportunityId = opp.Id,
                    ContactId     = oppIdToContactId.get(opp.Id),
                    Role          = 'Attendee',
                    IsPrimary     = true
                ));
            }
        }

        if (!rolesToInsert.isEmpty()) {
            insert rolesToInsert;
        }
    }

    private static void updateQuoteStatuses(Set<Id> approvedOppIds, Set<Id> rejectedOppIds) {
        Set<Id> allOppIds = new Set<Id>();
        allOppIds.addAll(approvedOppIds);
        allOppIds.addAll(rejectedOppIds);
        if (allOppIds.isEmpty()) return;

        List<Quote> quotesToUpdate = [
            SELECT Id, OpportunityId, Status
            FROM   Quote
            WHERE  OpportunityId IN :allOppIds
        ];

        for (Quote qt : quotesToUpdate) {
            if (approvedOppIds.contains(qt.OpportunityId)) {
                qt.Status = 'Accepted';
            } else if (rejectedOppIds.contains(qt.OpportunityId)) {
                qt.Status = 'Denied';
            }
        }

        if (!quotesToUpdate.isEmpty()) {
            update quotesToUpdate;
        }
    }

    private static void createOrdersForApprovedOpps(
        List<Opportunity> approvedOpps,
        Set<Id> approvedOppIds,
        Map<Id, Id> oppIdToAccountId
    ) {
        Set<Id> oppsWithExistingOrders = new Set<Id>();
        for (Order existingOrd : [
            SELECT OpportunityId
            FROM   Order
            WHERE  OpportunityId IN :approvedOppIds
        ]) {
            oppsWithExistingOrders.add(existingOrd.OpportunityId);
        }

        Map<Id, OpportunityLineItem> oppToLineItem = new Map<Id, OpportunityLineItem>();
        for (OpportunityLineItem oli : [
            SELECT OpportunityId, PricebookEntryId, PricebookEntry.Pricebook2Id, Quantity, UnitPrice
            FROM   OpportunityLineItem
            WHERE  OpportunityId IN :approvedOppIds
        ]) {
            if (!oppToLineItem.containsKey(oli.OpportunityId)) {
                oppToLineItem.put(oli.OpportunityId, oli);
            }
        }

        List<Order> ordersToInsert = new List<Order>();
        List<OpportunityLineItem> matchedLineItems = new List<OpportunityLineItem>();

        for (Opportunity opp : approvedOpps) {
            if (oppsWithExistingOrders.contains(opp.Id)) continue;

            Id resolvedAccountId = opp.AccountId != null
                ? opp.AccountId
                : oppIdToAccountId.get(opp.Id);
            OpportunityLineItem oli = oppToLineItem.get(opp.Id);
            if (resolvedAccountId == null || oli == null) continue;

            Id pricebookId = opp.Pricebook2Id != null
                ? opp.Pricebook2Id
                : oli.PricebookEntry.Pricebook2Id;

            ordersToInsert.add(new Order(
                AccountId     = resolvedAccountId,
                OpportunityId = opp.Id,
                EffectiveDate = Date.today(),
                Pricebook2Id  = pricebookId,
                Status        = 'Draft'
            ));
            matchedLineItems.add(oli);
        }

        if (ordersToInsert.isEmpty()) return;
        insert ordersToInsert;

        List<OrderItem> orderItemsToInsert = new List<OrderItem>();
        for (Integer i = 0; i < ordersToInsert.size(); i++) {
            Order ord = ordersToInsert[i];
            OpportunityLineItem oli = matchedLineItems[i];
            orderItemsToInsert.add(new OrderItem(
                OrderId          = ord.Id,
                PricebookEntryId = oli.PricebookEntryId,
                Quantity         = (oli.Quantity != null) ? oli.Quantity : 1,
                UnitPrice        = oli.UnitPrice
            ));
            ord.Status = 'Activated';
        }

        insert orderItemsToInsert;
        update ordersToInsert;
    }

    // ═══════════════════════════════════════
    // CAPACITY GUARD (OpportunityLineItem before insert)
    // ═══════════════════════════════════════
    /**
     * Prevents manual OpportunityLineItem bookings from exceeding Remaining_Seats__c
     * on Event Products unless Allow_Special_Requests__c is enabled.
     * Replaces the legacy Block_When_Full validation rule on Registration__c.
     */
    public static void guardCapacityOnLineItems(List<OpportunityLineItem> newItems) {
        if (bypassTrigger || bypassLineItemGuard) return;

        Set<Id> pbeIds = new Set<Id>();
        Set<Id> oppIds = new Set<Id>();
        for (OpportunityLineItem oli : newItems) {
            if (oli.PricebookEntryId != null) pbeIds.add(oli.PricebookEntryId);
            if (oli.OpportunityId != null) oppIds.add(oli.OpportunityId);
        }
        if (pbeIds.isEmpty()) return;

        Map<Id, PricebookEntry> pbeMap = new Map<Id, PricebookEntry>([
            SELECT Id,
                   Product2.Start_DateTime__c,
                   Product2.Remaining_Seats__c,
                   Product2.Allow_Special_Requests__c
            FROM   PricebookEntry
            WHERE  Id IN :pbeIds
        ]);

        Map<Id, Opportunity> oppMap = oppIds.isEmpty()
            ? new Map<Id, Opportunity>()
            : new Map<Id, Opportunity>([
                SELECT Id, Registration_Status__c
                FROM   Opportunity
                WHERE  Id IN :oppIds
            ]);

        for (OpportunityLineItem oli : newItems) {
            PricebookEntry pbe = pbeMap.get(oli.PricebookEntryId);
            if (pbe == null || pbe.Product2.Start_DateTime__c == null) continue;

            Opportunity parentOpp = oppMap.get(oli.OpportunityId);
            if (parentOpp != null &&
                (parentOpp.Registration_Status__c == 'Pending_Approval' ||
                 parentOpp.Registration_Status__c == 'Pending Approval')) {
                continue;
            }
            if (pbe.Product2.Allow_Special_Requests__c == true) {
                continue;
            }

            Decimal remaining = (pbe.Product2.Remaining_Seats__c != null)
                ? pbe.Product2.Remaining_Seats__c
                : 0;
            Decimal requested = (oli.Quantity != null) ? oli.Quantity : 1;

            if (remaining <= 0 || requested > remaining) {
                oli.addError('Sorry — this event is full. Please choose another upcoming event!');
            }
        }
    }
}
