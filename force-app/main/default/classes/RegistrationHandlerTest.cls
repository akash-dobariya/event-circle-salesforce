/**
 * RegistrationHandlerTest.cls
 * ───────────────────────────
 * Test class for RegistrationHandler (the trigger handler).
 * Covers seat decrements, bulk inserts, and deferred Lead conversion on VIP approval/rejection.
 */
@isTest
private class RegistrationHandlerTest {

    @TestSetup
    static void setupTestData() {
        Account acc = new Account(Name = 'Handler Test Corp');
        insert acc;

        Contact con = new Contact(
            FirstName = 'Handler',
            LastName  = 'Tester',
            Email     = 'handler@test.example.com',
            AccountId = acc.Id
        );
        insert con;

        Event__c evt = new Event__c(
            Name                      = 'Handler Test Event',
            Start_DateTime__c         = DateTime.now().addDays(30),
            Remaining_Seats__c        = 10,
            Allow_Special_Requests__c = true
        );
        insert evt;
    }

    @isTest
    static void testAfterInsert_Confirmed_DecrementSeats() {
        Event__c evt = [SELECT Id, Remaining_Seats__c FROM Event__c
                        WHERE Name = 'Handler Test Event' LIMIT 1];
        Contact con  = [SELECT Id, AccountId FROM Contact WHERE Email = 'handler@test.example.com' LIMIT 1];

        Opportunity opp = new Opportunity(
            Name      = 'Test Opp - Confirmed',
            StageName = 'Closed Won',
            CloseDate = Date.today().addDays(30),
            AccountId = con.AccountId
        );
        insert opp;

        Test.startTest();
        Registration__c reg = new Registration__c(
            Contact__c     = con.Id,
            Event__c       = evt.Id,
            Opportunity__c = opp.Id,
            Status__c      = 'Confirmed'
        );
        insert reg;
        Test.stopTest();

        Event__c updatedEvt = [SELECT Remaining_Seats__c FROM Event__c WHERE Id = :evt.Id];
        System.assertEquals(9, updatedEvt.Remaining_Seats__c,
            'Trigger should decrement seats by exactly 1 on Confirmed insert');
    }

    @isTest
    static void testAfterInsert_PendingApproval_NoDecrement() {
        Event__c evt = [SELECT Id, Remaining_Seats__c FROM Event__c
                        WHERE Name = 'Handler Test Event' LIMIT 1];
        Contact con  = [SELECT Id, AccountId FROM Contact
                        WHERE Email = 'handler@test.example.com' LIMIT 1];

        Opportunity opp = new Opportunity(
            Name      = 'Test Opp - Pending',
            StageName = 'Open',
            CloseDate = Date.today().addDays(30),
            AccountId = con.AccountId
        );
        insert opp;

        Test.startTest();
        Registration__c reg = new Registration__c(
            Contact__c     = con.Id,
            Event__c       = evt.Id,
            Opportunity__c = opp.Id,
            Status__c      = 'Pending Approval'
        );
        insert reg;
        Test.stopTest();

        Event__c updatedEvt = [SELECT Remaining_Seats__c FROM Event__c WHERE Id = :evt.Id];
        System.assertEquals(10, updatedEvt.Remaining_Seats__c,
            'Trigger should NOT decrement seats for Pending Approval insert');
    }

    @isTest
    static void testAfterUpdate_Approved_DecrementSeatsAndUpdateOpp() {
        Event__c evt = [SELECT Id, Remaining_Seats__c FROM Event__c
                        WHERE Name = 'Handler Test Event' LIMIT 1];
        Contact con  = [SELECT Id, AccountId FROM Contact
                        WHERE Email = 'handler@test.example.com' LIMIT 1];

        Opportunity opp = new Opportunity(
            Name      = 'Test Opp - Approval',
            StageName = 'Open',
            CloseDate = Date.today().addDays(30),
            AccountId = con.AccountId
        );
        insert opp;

        Registration__c reg = new Registration__c(
            Contact__c     = con.Id,
            Event__c       = evt.Id,
            Opportunity__c = opp.Id,
            Status__c      = 'Pending Approval'
        );
        insert reg;

        Test.startTest();
        reg.Status__c = 'Approved';
        update reg;
        Test.stopTest();

        Event__c updatedEvt = [SELECT Remaining_Seats__c FROM Event__c WHERE Id = :evt.Id];
        System.assertEquals(9, updatedEvt.Remaining_Seats__c,
            'Trigger should decrement seats when status changes to Approved');

        Opportunity updatedOpp = [SELECT StageName FROM Opportunity WHERE Id = :opp.Id];
        System.assertEquals('Closed Won', updatedOpp.StageName,
            'Trigger should update Opportunity to Closed Won when registration is Approved');
    }

    @isTest
    static void testBulkInsert_MultipleConfirmed() {
        Event__c evt = [SELECT Id, Remaining_Seats__c FROM Event__c
                        WHERE Name = 'Handler Test Event' LIMIT 1];
        Contact con  = [SELECT Id, AccountId FROM Contact
                        WHERE Email = 'handler@test.example.com' LIMIT 1];

        List<Opportunity> opps = new List<Opportunity>();
        for (Integer i = 0; i < 5; i++) {
            opps.add(new Opportunity(
                Name      = 'Bulk Opp ' + i,
                StageName = 'Closed Won',
                CloseDate = Date.today().addDays(30),
                AccountId = con.AccountId
            ));
        }
        insert opps;

        List<Registration__c> regs = new List<Registration__c>();
        for (Integer i = 0; i < 5; i++) {
            regs.add(new Registration__c(
                Contact__c     = con.Id,
                Event__c       = evt.Id,
                Opportunity__c = opps[i].Id,
                Status__c      = 'Confirmed'
            ));
        }

        Test.startTest();
        insert regs;
        Test.stopTest();

        Event__c updatedEvt = [SELECT Remaining_Seats__c FROM Event__c WHERE Id = :evt.Id];
        System.assertEquals(5, updatedEvt.Remaining_Seats__c,
            'Bulk: Trigger should decrement seats by exactly 5 for 5 confirmed registrations');
    }

    @isTest
    static void testAfterInsert_Rejected_NoDecrement() {
        Event__c evt = [SELECT Id, Remaining_Seats__c FROM Event__c
                        WHERE Name = 'Handler Test Event' LIMIT 1];
        Contact con  = [SELECT Id, AccountId FROM Contact
                        WHERE Email = 'handler@test.example.com' LIMIT 1];

        Opportunity opp = new Opportunity(
            Name      = 'Test Opp - Rejected',
            StageName = 'Closed Lost',
            CloseDate = Date.today().addDays(30),
            AccountId = con.AccountId
        );
        insert opp;

        Test.startTest();
        Registration__c reg = new Registration__c(
            Contact__c     = con.Id,
            Event__c       = evt.Id,
            Opportunity__c = opp.Id,
            Status__c      = 'Rejected'
        );
        insert reg;
        Test.stopTest();

        Event__c updatedEvt = [SELECT Remaining_Seats__c FROM Event__c WHERE Id = :evt.Id];
        System.assertEquals(10, updatedEvt.Remaining_Seats__c,
            'Trigger should NOT decrement seats for Rejected registration');
    }

    @isTest
    static void testAfterUpdate_VipApproved_ConvertsOpenLead() {
        Event__c evt = [SELECT Id, Remaining_Seats__c FROM Event__c
                        WHERE Name = 'Handler Test Event' LIMIT 1];

        Lead openLead = new Lead(
            FirstName = 'Vip',
            LastName  = 'Guest',
            Email     = 'vip.approve@test.example.com',
            Company   = 'VIP Corp',
            Status    = 'Open - Not Contacted'
        );
        insert openLead;

        Opportunity opp = new Opportunity(
            Name      = 'VIP Opp - Approve',
            StageName = 'Open',
            CloseDate = Date.today().addDays(30)
        );
        insert opp;

        Registration__c reg = new Registration__c(
            Name           = 'Vip Guest',
            Email_ID__c    = 'vip.approve@test.example.com',
            Event__c       = evt.Id,
            Opportunity__c = opp.Id,
            Status__c      = 'Pending Approval'
        );
        insert reg;

        Test.startTest();
        reg.Status__c = 'Approved';
        update reg;
        Test.stopTest();

        Lead convertedLead = [SELECT IsConverted, ConvertedContactId FROM Lead WHERE Id = :openLead.Id];
        System.assertEquals(true, convertedLead.IsConverted,
            'Approving VIP registration should convert the Open Lead');

        Registration__c updatedReg = [SELECT Contact__c FROM Registration__c WHERE Id = :reg.Id];
        System.assertEquals(convertedLead.ConvertedContactId, updatedReg.Contact__c,
            'Approved registration should link to the converted Contact');

        Opportunity updatedOpp = [SELECT StageName, AccountId FROM Opportunity WHERE Id = :opp.Id];
        System.assertEquals('Closed Won', updatedOpp.StageName);
        System.assertNotEquals(null, updatedOpp.AccountId,
            'Opportunity should be linked to the converted Account');

        Event__c updatedEvt = [SELECT Remaining_Seats__c FROM Event__c WHERE Id = :evt.Id];
        System.assertEquals(9, updatedEvt.Remaining_Seats__c);
    }

    @isTest
    static void testAfterUpdate_VipRejected_LeadStaysOpen() {
        Event__c evt = [SELECT Id, Remaining_Seats__c FROM Event__c
                        WHERE Name = 'Handler Test Event' LIMIT 1];

        Lead openLead = new Lead(
            FirstName = 'Vip',
            LastName  = 'Declined',
            Email     = 'vip.reject@test.example.com',
            Company   = 'VIP Corp',
            Status    = 'Open - Not Contacted'
        );
        insert openLead;

        Opportunity opp = new Opportunity(
            Name      = 'VIP Opp - Reject',
            StageName = 'Open',
            CloseDate = Date.today().addDays(30)
        );
        insert opp;

        Registration__c reg = new Registration__c(
            Name           = 'Vip Declined',
            Email_ID__c    = 'vip.reject@test.example.com',
            Event__c       = evt.Id,
            Opportunity__c = opp.Id,
            Status__c      = 'Pending Approval'
        );
        insert reg;

        Test.startTest();
        reg.Status__c = 'Rejected';
        update reg;
        Test.stopTest();

        Lead stillOpenLead = [SELECT Status, IsConverted FROM Lead WHERE Id = :openLead.Id];
        System.assertEquals(false, stillOpenLead.IsConverted,
            'Rejecting VIP registration must NOT convert the Lead');
        System.assertEquals('Open - Not Contacted', stillOpenLead.Status,
            'Rejecting VIP registration must leave Lead Status Open');

        Opportunity updatedOpp = [SELECT StageName FROM Opportunity WHERE Id = :opp.Id];
        System.assertEquals('Closed Lost', updatedOpp.StageName);

        Event__c updatedEvt = [SELECT Remaining_Seats__c FROM Event__c WHERE Id = :evt.Id];
        System.assertEquals(10, updatedEvt.Remaining_Seats__c);
    }
}
