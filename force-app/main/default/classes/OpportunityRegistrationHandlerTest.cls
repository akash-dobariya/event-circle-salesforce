/**
 * OpportunityRegistrationHandlerTest.cls
 * ──────────────────────────────────────
 * Unit tests for OpportunityRegistrationHandler, OpportunityTrigger,
 * and OpportunityLineItemTrigger capacity guard.
 */
@isTest
private class OpportunityRegistrationHandlerTest {

    @TestSetup
    static void setupTestData() {
        Id stdPbId = Test.getStandardPricebookId();

        Account acc = new Account(Name = 'Handler Test Corp');
        insert acc;

        Contact con = new Contact(
            FirstName = 'Handler',
            LastName  = 'Tester',
            Email     = 'handler@test.example.com',
            AccountId = acc.Id
        );
        insert con;

        Product2 openEvt = new Product2(
            Name                      = 'Handler Test Event',
            IsActive                  = true,
            Start_DateTime__c         = DateTime.now().addDays(30),
            Max_Seats__c              = 10,
            Remaining_Seats__c        = 10,
            Total_Registrations__c    = 0,
            Allow_Special_Requests__c = true
        );

        Product2 fullNoVipEvt = new Product2(
            Name                      = 'Full Guarded Event',
            IsActive                  = true,
            Start_DateTime__c         = DateTime.now().addDays(40),
            Max_Seats__c              = 5,
            Remaining_Seats__c        = 0,
            Total_Registrations__c    = 5,
            Allow_Special_Requests__c = false
        );
        insert new List<Product2>{ openEvt, fullNoVipEvt };

        insert new List<PricebookEntry>{
            new PricebookEntry(Pricebook2Id = stdPbId, Product2Id = openEvt.Id, UnitPrice = 50, IsActive = true),
            new PricebookEntry(Pricebook2Id = stdPbId, Product2Id = fullNoVipEvt.Id, UnitPrice = 25, IsActive = true)
        };
    }

    @isTest
    static void testAfterInsert_ConfirmedAndBulk_UpdatesSeatCounters() {
        Product2 evt = [SELECT Id FROM Product2 WHERE Name = 'Handler Test Event' LIMIT 1];
        Account acc = [SELECT Id FROM Account WHERE Name = 'Handler Test Corp' LIMIT 1];

        List<Opportunity> opps = new List<Opportunity>();
        for (Integer i = 0; i < 4; i++) {
            opps.add(new Opportunity(
                Name                   = 'Bulk Opp ' + i,
                StageName              = 'Closed Won',
                CloseDate              = Date.today().addDays(30),
                AccountId              = acc.Id,
                Event_Product__c       = evt.Id,
                Registration_Status__c = 'Confirmed'
            ));
        }

        Test.startTest();
        insert opps;
        Test.stopTest();

        Product2 updated = [SELECT Remaining_Seats__c, Total_Registrations__c FROM Product2 WHERE Id = :evt.Id];
        System.assertEquals(6, updated.Remaining_Seats__c);
        System.assertEquals(4, updated.Total_Registrations__c);
    }

    @isTest
    static void testAfterUpdate_VipApproved_ConvertsLeadAndCreatesOrder() {
        Id stdPbId = Test.getStandardPricebookId();
        Product2 evt = [SELECT Id FROM Product2 WHERE Name = 'Handler Test Event' LIMIT 1];
        PricebookEntry pbe = [SELECT Id, UnitPrice FROM PricebookEntry WHERE Product2Id = :evt.Id LIMIT 1];

        Lead openLead = new Lead(
            FirstName        = 'Vip',
            LastName         = 'Guest',
            Email            = 'vip.approve@test.example.com',
            Company          = 'VIP Corp',
            Status           = 'Open - Not Contacted',
            Event_Product__c = evt.Id
        );
        insert openLead;

        Opportunity opp = new Opportunity(
            Name                   = 'VIP Opp - Approve',
            StageName              = 'Proposal/Price Quote',
            CloseDate              = Date.today().addDays(30),
            Pricebook2Id           = stdPbId,
            Event_Product__c       = evt.Id,
            Registration_Status__c = 'Pending_Approval',
            Email_ID__c            = 'vip.approve@test.example.com'
        );
        insert opp;

        insert new OpportunityLineItem(
            OpportunityId    = opp.Id,
            PricebookEntryId = pbe.Id,
            Quantity         = 1,
            UnitPrice        = pbe.UnitPrice
        );

        Quote qt = new Quote(
            OpportunityId = opp.Id,
            Name          = 'VIP Opp Quote',
            Pricebook2Id  = stdPbId,
            Status        = 'In Review'
        );
        insert qt;

        Test.startTest();
        opp.Registration_Status__c = 'Approved';
        update opp;
        Test.stopTest();

        Lead converted = [SELECT IsConverted, ConvertedContactId FROM Lead WHERE Id = :openLead.Id];
        System.assertEquals(true, converted.IsConverted);

        Opportunity updatedOpp = [SELECT StageName, AccountId FROM Opportunity WHERE Id = :opp.Id];
        System.assertEquals('Closed Won', updatedOpp.StageName);
        System.assertNotEquals(null, updatedOpp.AccountId);

        System.assertEquals(1, [
            SELECT COUNT() FROM OpportunityContactRole
            WHERE OpportunityId = :opp.Id AND ContactId = :converted.ConvertedContactId
        ]);

        Quote updatedQt = [SELECT Status FROM Quote WHERE Id = :qt.Id];
        System.assertEquals('Accepted', updatedQt.Status);

        Order ord = [SELECT Status FROM Order WHERE OpportunityId = :opp.Id LIMIT 1];
        System.assertEquals('Activated', ord.Status);

        Product2 updatedEvt = [SELECT Remaining_Seats__c, Total_Registrations__c FROM Product2 WHERE Id = :evt.Id];
        System.assertEquals(9, updatedEvt.Remaining_Seats__c);
        System.assertEquals(1, updatedEvt.Total_Registrations__c);
    }

    @isTest
    static void testAfterUpdate_VipRejected_KeepsLeadOpenAndDeniesQuote() {
        Id stdPbId = Test.getStandardPricebookId();
        Product2 evt = [SELECT Id FROM Product2 WHERE Name = 'Handler Test Event' LIMIT 1];

        Lead openLead = new Lead(
            FirstName        = 'Vip',
            LastName         = 'Declined',
            Email            = 'vip.reject@test.example.com',
            Company          = 'VIP Corp',
            Status           = 'Open - Not Contacted',
            Event_Product__c = evt.Id
        );
        insert openLead;

        Opportunity opp = new Opportunity(
            Name                   = 'VIP Opp - Reject',
            StageName              = 'Proposal/Price Quote',
            CloseDate              = Date.today().addDays(30),
            Pricebook2Id           = stdPbId,
            Event_Product__c       = evt.Id,
            Registration_Status__c = 'Pending_Approval',
            Email_ID__c            = 'vip.reject@test.example.com'
        );
        insert opp;

        Quote qt = new Quote(
            OpportunityId = opp.Id,
            Name          = 'VIP Reject Quote',
            Pricebook2Id  = stdPbId,
            Status        = 'In Review'
        );
        insert qt;

        Test.startTest();
        opp.Registration_Status__c = 'Rejected';
        update opp;
        Test.stopTest();

        Lead stillOpen = [SELECT Status, IsConverted FROM Lead WHERE Id = :openLead.Id];
        System.assertEquals(false, stillOpen.IsConverted);
        System.assertEquals('Open - Not Contacted', stillOpen.Status);

        Opportunity updatedOpp = [SELECT StageName FROM Opportunity WHERE Id = :opp.Id];
        System.assertEquals('Closed Lost', updatedOpp.StageName);

        Quote updatedQt = [SELECT Status FROM Quote WHERE Id = :qt.Id];
        System.assertEquals('Denied', updatedQt.Status);
    }

    @isTest
    static void testLineItemCapacityGuard_BlocksFullManualBooking() {
        Id stdPbId = Test.getStandardPricebookId();
        Product2 fullEvt = [SELECT Id FROM Product2 WHERE Name = 'Full Guarded Event' LIMIT 1];
        PricebookEntry pbe = [SELECT Id, UnitPrice FROM PricebookEntry WHERE Product2Id = :fullEvt.Id LIMIT 1];
        Account acc = [SELECT Id FROM Account WHERE Name = 'Handler Test Corp' LIMIT 1];

        Opportunity manualOpp = new Opportunity(
            Name             = 'Manual Booking Test',
            StageName        = 'Prospecting',
            CloseDate        = Date.today().addDays(20),
            AccountId        = acc.Id,
            Pricebook2Id     = stdPbId,
            Event_Product__c = fullEvt.Id
        );
        insert manualOpp;

        OpportunityLineItem oli = new OpportunityLineItem(
            OpportunityId    = manualOpp.Id,
            PricebookEntryId = pbe.Id,
            Quantity         = 1,
            UnitPrice        = pbe.UnitPrice
        );

        Boolean threwError = false;
        Test.startTest();
        try {
            insert oli;
        } catch (DmlException e) {
            threwError = e.getMessage().contains('Sorry — this event is full');
        }
        Test.stopTest();

        System.assertEquals(true, threwError,
            'OpportunityLineItemTrigger must block manual bookings on full events without special requests');
    }
}
