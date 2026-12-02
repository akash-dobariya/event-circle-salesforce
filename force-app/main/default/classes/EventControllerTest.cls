/**
 * EventControllerTest.cls
 * ───────────────────────
 * Test class for EventController (Standard Objects: Product2, PricebookEntry,
 * Opportunity, OpportunityContactRole, OpportunityLineItem, Quote, Order).
 */
@isTest
private class EventControllerTest {

    @TestSetup
    static void setupTestData() {
        Id stdPricebookId = Test.getStandardPricebookId();

        Product2 openEvent = new Product2(
            Name                      = 'Salesforce Summit 2027',
            IsActive                  = true,
            Start_DateTime__c         = DateTime.now().addDays(30),
            Max_Seats__c              = 10,
            Remaining_Seats__c        = 10,
            Total_Registrations__c    = 0,
            Allow_Special_Requests__c = false,
            Category__c               = 'Education'
        );

        Product2 fullEventNoSpecial = new Product2(
            Name                      = 'DevOps Conference',
            IsActive                  = true,
            Start_DateTime__c         = DateTime.now().addDays(60),
            Max_Seats__c              = 10,
            Remaining_Seats__c        = 0,
            Total_Registrations__c    = 10,
            Allow_Special_Requests__c = false,
            Category__c               = 'Education'
        );

        Product2 fullEventSpecial = new Product2(
            Name                      = 'VIP Gala Night',
            IsActive                  = true,
            Start_DateTime__c         = DateTime.now().addDays(45),
            Max_Seats__c              = 10,
            Remaining_Seats__c        = 0,
            Total_Registrations__c    = 10,
            Allow_Special_Requests__c = true,
            Category__c               = 'Sports'
        );

        Product2 pastEvent = new Product2(
            Name                      = 'Past Meetup',
            IsActive                  = true,
            Start_DateTime__c         = DateTime.now().addDays(-10),
            Max_Seats__c              = 5,
            Remaining_Seats__c        = 5,
            Total_Registrations__c    = 0,
            Allow_Special_Requests__c = false
        );

        Product2 nonEventSample = new Product2(
            Name     = 'GenWatt Sample Product',
            IsActive = true
        );

        List<Product2> products = new List<Product2>{
            openEvent, fullEventNoSpecial, fullEventSpecial, pastEvent, nonEventSample
        };
        insert products;

        List<PricebookEntry> entries = new List<PricebookEntry>();
        for (Product2 prod : products) {
            entries.add(new PricebookEntry(
                Pricebook2Id = stdPricebookId,
                Product2Id   = prod.Id,
                UnitPrice    = (prod.Name == 'VIP Gala Night') ? 99 : 0,
                IsActive     = true
            ));
        }
        insert entries;
    }

    private static Map<String, Object> buildLeadData(String emailPrefix) {
        return new Map<String, Object>{
            'firstName' => 'Akash',
            'lastName'  => 'Test',
            'email'     => emailPrefix + '@test.example.com',
            'phone'     => '9876543210',
            'jobTitle'  => 'Developer',
            'company'   => 'Evoqtech'
        };
    }

    private static Map<String, Object> buildWizardData(Id productId, String emailPrefix, Id leadId) {
        return new Map<String, Object>{
            'firstName'         => 'Akash',
            'lastName'          => 'Test',
            'email'             => emailPrefix + '@test.example.com',
            'phone'             => '9876543210',
            'jobTitle'          => 'Developer',
            'qualification'     => 'B.Tech',
            'company'           => 'Evoqtech',
            'yearsOfExperience' => 3,
            'eventId'           => productId,
            'leadId'            => leadId
        };
    }

    @isTest
    static void testGetOpenEvents() {
        Test.startTest();
        List<Map<String, Object>> events = EventController.getOpenEvents();
        Test.stopTest();

        System.assertEquals(3, events.size(),
            'Expected 3 future active events (past and non-event products excluded)');
        System.assertEquals('DevOps Conference', (String) events[0].get('Name'),
            'First event should be the furthest future one (DESC order)');
    }

    @isTest
    static void testSaveEarlyLead_AndAbandonment() {
        Map<String, Object> leadData = buildLeadData('abandon');

        Test.startTest();
        Id leadId1 = EventController.saveEarlyLead(leadData);
        leadData.put('phone', '9999988888');
        Id leadId2 = EventController.saveEarlyLead(leadData);
        Test.stopTest();

        System.assertEquals(leadId1, leadId2,
            'Should update the existing unconverted Lead instead of creating a duplicate');

        Lead savedLead = [SELECT Status, IsConverted, Phone FROM Lead WHERE Id = :leadId1];
        System.assertEquals('Open - Not Contacted', savedLead.Status);
        System.assertEquals(false, savedLead.IsConverted);
        System.assertEquals('9999988888', savedLead.Phone);
    }

    @isTest
    static void testScenario1_NormalBooking() {
        Product2 evt = [SELECT Id, Remaining_Seats__c FROM Product2
                        WHERE Name = 'Salesforce Summit 2027' LIMIT 1];
        Id leadId = EventController.saveEarlyLead(buildLeadData('scenario1'));
        Map<String, Object> data = buildWizardData(evt.Id, 'scenario1', leadId);

        Test.startTest();
        String result = EventController.registerCandidate(data);
        Test.stopTest();

        System.assertEquals('Confirmed', result);

        Opportunity opp = [
            SELECT Id, StageName, Registration_Status__c, Event_Product__c,
                   Job_Title__c, Qualification__c, Years_of_Experience__c,
                   Show_on_Account__c, AccountId
            FROM   Opportunity
            WHERE  Event_Product__c = :evt.Id
            LIMIT  1
        ];
        System.assertEquals('Closed Won', opp.StageName);
        System.assertEquals('Confirmed', opp.Registration_Status__c);
        System.assertEquals(false, opp.Show_on_Account__c);
        System.assertNotEquals(null, opp.AccountId);
        System.assertEquals('Developer', opp.Job_Title__c);
        System.assertEquals('B.Tech', opp.Qualification__c);
        System.assertEquals(3, opp.Years_of_Experience__c);

        System.assertEquals(1, [SELECT COUNT() FROM OpportunityContactRole WHERE OpportunityId = :opp.Id]);
        System.assertEquals(1, [SELECT COUNT() FROM OpportunityLineItem WHERE OpportunityId = :opp.Id]);

        Quote qt = [SELECT Status FROM Quote WHERE OpportunityId = :opp.Id LIMIT 1];
        System.assertEquals('Accepted', qt.Status);

        Order ord = [SELECT Status FROM Order WHERE OpportunityId = :opp.Id LIMIT 1];
        System.assertEquals('Activated', ord.Status);

        Product2 updatedEvt = [
            SELECT Remaining_Seats__c, Total_Registrations__c
            FROM   Product2
            WHERE  Id = :evt.Id
        ];
        System.assertEquals(9, updatedEvt.Remaining_Seats__c);
        System.assertEquals(1, updatedEvt.Total_Registrations__c);

        Lead convertedLead = [SELECT IsConverted, Event_Product__c FROM Lead WHERE Id = :leadId];
        System.assertEquals(true, convertedLead.IsConverted);
        System.assertEquals(evt.Id, convertedLead.Event_Product__c);
    }

    @isTest
    static void testScenario1_LastSeatBookingSucceeds() {
        Product2 lastSeatEvt = new Product2(
            Name                      = 'Last Seat Workshop',
            IsActive                  = true,
            Start_DateTime__c         = DateTime.now().addDays(15),
            Max_Seats__c              = 1,
            Remaining_Seats__c        = 1,
            Total_Registrations__c    = 0,
            Allow_Special_Requests__c = false
        );
        insert lastSeatEvt;
        insert new PricebookEntry(
            Pricebook2Id = Test.getStandardPricebookId(),
            Product2Id   = lastSeatEvt.Id,
            UnitPrice    = 0,
            IsActive     = true
        );

        Id leadId = EventController.saveEarlyLead(buildLeadData('lastseat'));

        Test.startTest();
        String result = EventController.registerCandidate(buildWizardData(lastSeatEvt.Id, 'lastseat', leadId));
        Test.stopTest();

        System.assertEquals('Confirmed', result);
        Product2 updated = [SELECT Remaining_Seats__c, Total_Registrations__c FROM Product2 WHERE Id = :lastSeatEvt.Id];
        System.assertEquals(0, updated.Remaining_Seats__c);
        System.assertEquals(1, updated.Total_Registrations__c);
    }

    @isTest
    static void testScenario2_FullNoSpecial() {
        Product2 evt = [SELECT Id FROM Product2 WHERE Name = 'DevOps Conference' LIMIT 1];
        Id leadId = EventController.saveEarlyLead(buildLeadData('scenario2'));
        Map<String, Object> data = buildWizardData(evt.Id, 'scenario2', leadId);

        Test.startTest();
        String result = EventController.registerCandidate(data);
        Test.stopTest();

        System.assertEquals('Rejected', result);

        Lead openLead = [SELECT Status, IsConverted, Event_Product__c FROM Lead WHERE Id = :leadId];
        System.assertEquals(false, openLead.IsConverted);
        System.assertEquals('Open - Not Contacted', openLead.Status);
        System.assertEquals(evt.Id, openLead.Event_Product__c);

        Opportunity opp = [
            SELECT StageName, Registration_Status__c
            FROM   Opportunity
            WHERE  Event_Product__c = :evt.Id
            LIMIT  1
        ];
        System.assertEquals('Closed Lost', opp.StageName);
        System.assertEquals('Rejected', opp.Registration_Status__c);
    }

    @isTest
    static void testScenario3_SpecialRequest() {
        Product2 evt = [SELECT Id FROM Product2 WHERE Name = 'VIP Gala Night' LIMIT 1];
        Id leadId = EventController.saveEarlyLead(buildLeadData('scenario3'));
        Map<String, Object> data = buildWizardData(evt.Id, 'scenario3', leadId);

        Test.startTest();
        String result = EventController.registerCandidate(data);
        Test.stopTest();

        System.assertEquals('Pending Approval', result);

        Opportunity opp = [
            SELECT Id, StageName, Registration_Status__c, AccountId
            FROM   Opportunity
            WHERE  Event_Product__c = :evt.Id
            LIMIT  1
        ];
        System.assertEquals('Pending_Approval', opp.Registration_Status__c);
        System.assertEquals('Proposal/Price Quote', opp.StageName);
        System.assertEquals(null, opp.AccountId);

        Quote qt = [SELECT Status FROM Quote WHERE OpportunityId = :opp.Id LIMIT 1];
        System.assertEquals('In Review', qt.Status);
        System.assertEquals(0, [SELECT COUNT() FROM Order WHERE OpportunityId = :opp.Id],
            'Order must wait until VIP approval converts the Lead');

        Lead pendingLead = [SELECT Status, IsConverted FROM Lead WHERE Id = :leadId];
        System.assertEquals(false, pendingLead.IsConverted);
        System.assertEquals('Open - Not Contacted', pendingLead.Status);

        if (![SELECT Id FROM ProcessDefinition WHERE TableEnumOrId = 'Opportunity' AND State = 'Active'].isEmpty()) {
            List<ProcessInstance> approvals = [
                SELECT Status FROM ProcessInstance WHERE TargetObjectId = :opp.Id
            ];
            System.assertEquals(1, approvals.size());
            System.assertEquals('Pending', approvals[0].Status);
        }
    }

    @isTest
    static void testExistingContactDedupe() {
        Account acc = new Account(Name = 'Existing Corp');
        insert acc;
        Contact existingContact = new Contact(
            FirstName = 'Existing',
            LastName  = 'User',
            Email     = 'dedupe@test.example.com',
            AccountId = acc.Id
        );
        insert existingContact;

        Product2 evt = [SELECT Id FROM Product2 WHERE Name = 'Salesforce Summit 2027' LIMIT 1];

        Test.startTest();
        String result = EventController.registerCandidate(buildWizardData(evt.Id, 'dedupe', null));
        Test.stopTest();

        System.assertEquals('Confirmed', result);

        Opportunity opp = [SELECT Id, AccountId FROM Opportunity WHERE Event_Product__c = :evt.Id LIMIT 1];
        System.assertEquals(acc.Id, opp.AccountId);

        OpportunityContactRole ocr = [
            SELECT ContactId FROM OpportunityContactRole WHERE OpportunityId = :opp.Id LIMIT 1
        ];
        System.assertEquals(existingContact.Id, ocr.ContactId);
        System.assertEquals(1, [SELECT COUNT() FROM Contact WHERE Email = 'dedupe@test.example.com']);
    }
}
