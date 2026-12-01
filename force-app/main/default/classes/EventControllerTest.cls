/**
 * EventControllerTest.cls
 * ───────────────────────
 * Test class for EventController — covers getOpenEvents, saveEarlyLead,
 * abandonment, all 3 registration scenarios, and Contact deduplication.
 */
@isTest
private class EventControllerTest {

    @TestSetup
    static void setupTestData() {
        Event__c openEvent = new Event__c(
            Name                      = 'Salesforce Summit 2027',
            Start_DateTime__c         = DateTime.now().addDays(30),
            Remaining_Seats__c        = 10,
            Allow_Special_Requests__c = false
        );

        Event__c fullEventNoSpecial = new Event__c(
            Name                      = 'DevOps Conference',
            Start_DateTime__c         = DateTime.now().addDays(60),
            Remaining_Seats__c        = 0,
            Allow_Special_Requests__c = false
        );

        Event__c fullEventSpecial = new Event__c(
            Name                      = 'VIP Gala Night',
            Start_DateTime__c         = DateTime.now().addDays(45),
            Remaining_Seats__c        = 0,
            Allow_Special_Requests__c = true
        );

        Event__c pastEvent = new Event__c(
            Name                      = 'Past Meetup',
            Start_DateTime__c         = DateTime.now().addDays(-10),
            Remaining_Seats__c        = 5,
            Allow_Special_Requests__c = false
        );

        insert new List<Event__c>{ openEvent, fullEventNoSpecial, fullEventSpecial, pastEvent };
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

    private static Map<String, Object> buildWizardData(Id eventId, String emailPrefix, Id leadId) {
        return new Map<String, Object>{
            'firstName'         => 'Akash',
            'lastName'          => 'Test',
            'email'             => emailPrefix + '@test.example.com',
            'phone'             => '9876543210',
            'jobTitle'          => 'Developer',
            'qualification'     => 'B.Tech',
            'company'           => 'Evoqtech',
            'yearsOfExperience' => 3,
            'eventId'           => eventId,
            'leadId'            => leadId
        };
    }

    @isTest
    static void testGetOpenEvents() {
        Test.startTest();
        List<Event__c> events = EventController.getOpenEvents();
        Test.stopTest();

        System.assertEquals(3, events.size(),
            'Expected 3 future events (past event should be excluded by date filter)');
        System.assertEquals('DevOps Conference', events[0].Name,
            'First event should be the furthest future one (DESC order)');
    }

    @isTest
    static void testSaveEarlyLead_AndAbandonment() {
        Map<String, Object> leadData = buildLeadData('abandon');

        Test.startTest();
        Id leadId1 = EventController.saveEarlyLead(leadData);
        // Simulate user going back, updating phone, and advancing to Step 3 again
        leadData.put('phone', '9999988888');
        Id leadId2 = EventController.saveEarlyLead(leadData);
        Test.stopTest();

        System.assertEquals(leadId1, leadId2,
            'Should update the existing unconverted Lead instead of creating a duplicate');

        Lead savedLead = [SELECT Status, IsConverted, Phone FROM Lead WHERE Id = :leadId1];
        System.assertEquals('Open - Not Contacted', savedLead.Status,
            'Early lead should remain Open when user abandons on Step 3');
        System.assertEquals(false, savedLead.IsConverted,
            'Abandoned lead should not be converted');
        System.assertEquals('9999988888', savedLead.Phone,
            'Lead phone should reflect updated value');
    }

    @isTest
    static void testScenario1_NormalBooking() {
        Event__c evt = [SELECT Id, Remaining_Seats__c FROM Event__c
                        WHERE Name = 'Salesforce Summit 2027' LIMIT 1];
        Id leadId = EventController.saveEarlyLead(buildLeadData('scenario1'));
        Map<String, Object> data = buildWizardData(evt.Id, 'scenario1', leadId);

        Test.startTest();
        String result = EventController.registerCandidate(data);
        Test.stopTest();

        System.assertEquals('Confirmed', result,
            'Scenario 1: Registration should be Confirmed when seats are available');

        Registration__c reg = [SELECT Status__c, Job_Title__c, Qualification__c,
                                      Years_of_Experience__c, Event__c, Opportunity__c, Contact__c
                               FROM Registration__c
                               WHERE Event__c = :evt.Id LIMIT 1];
        System.assertEquals('Confirmed', reg.Status__c);
        System.assertNotEquals(null, reg.Contact__c, 'Contact should be linked on Confirmed');
        System.assertEquals('Developer', reg.Job_Title__c);
        System.assertEquals('B.Tech', reg.Qualification__c);
        System.assertEquals(3, reg.Years_of_Experience__c);

        Event__c updatedEvt = [SELECT Remaining_Seats__c FROM Event__c WHERE Id = :evt.Id];
        System.assertEquals(9, updatedEvt.Remaining_Seats__c,
            'Scenario 1: Remaining seats should decrement by exactly 1 (10 -> 9)');

        Opportunity opp = [SELECT StageName FROM Opportunity WHERE Id = :reg.Opportunity__c];
        System.assertEquals('Closed Won', opp.StageName);

        Lead convertedLead = [SELECT IsConverted, ConvertedContactId FROM Lead WHERE Id = :leadId];
        System.assertEquals(true, convertedLead.IsConverted,
            'Confirmed registration must convert the Lead');
    }

    @isTest
    static void testScenario2_FullNoSpecial() {
        Event__c evt = [SELECT Id, Remaining_Seats__c FROM Event__c
                        WHERE Name = 'DevOps Conference' LIMIT 1];
        Id leadId = EventController.saveEarlyLead(buildLeadData('scenario2'));
        Map<String, Object> data = buildWizardData(evt.Id, 'scenario2', leadId);

        Test.startTest();
        String result = EventController.registerCandidate(data);
        Test.stopTest();

        System.assertEquals('Rejected', result,
            'Scenario 2: Should be Rejected when event is full and no special requests');

        // Lead must stay Open (not converted)
        Lead openLead = [SELECT Status, IsConverted FROM Lead WHERE Id = :leadId];
        System.assertEquals(false, openLead.IsConverted,
            'Scenario 2: Lead should NOT be converted on rejection');
        System.assertEquals('Open - Not Contacted', openLead.Status,
            'Scenario 2: Lead should remain Open');

        Opportunity opp = [SELECT StageName FROM Opportunity WHERE Name LIKE '%DevOps Conference%' LIMIT 1];
        System.assertEquals('Closed Lost', opp.StageName,
            'Scenario 2: Opportunity should be Closed Lost');

        Event__c updatedEvt = [SELECT Remaining_Seats__c FROM Event__c WHERE Id = :evt.Id];
        System.assertEquals(0, updatedEvt.Remaining_Seats__c);
    }

    @isTest
    static void testScenario3_SpecialRequest() {
        Event__c evt = [SELECT Id, Remaining_Seats__c FROM Event__c
                        WHERE Name = 'VIP Gala Night' LIMIT 1];
        Id leadId = EventController.saveEarlyLead(buildLeadData('scenario3'));
        Map<String, Object> data = buildWizardData(evt.Id, 'scenario3', leadId);

        Test.startTest();
        String result = EventController.registerCandidate(data);
        Test.stopTest();

        System.assertEquals('Pending Approval', result,
            'Scenario 3: Should be Pending Approval when full but special requests allowed');

        Registration__c reg = [SELECT Status__c, Opportunity__c, Contact__c
                               FROM Registration__c
                               WHERE Event__c = :evt.Id LIMIT 1];
        System.assertEquals('Pending Approval', reg.Status__c);
        System.assertEquals(null, reg.Contact__c,
            'Contact should NOT be created yet while VIP request is Pending Approval');

        // Lead must stay Open until VIP request is Approved
        Lead pendingLead = [SELECT Status, IsConverted FROM Lead WHERE Id = :leadId];
        System.assertEquals(false, pendingLead.IsConverted,
            'Scenario 3: Lead should NOT be converted while Pending Approval');
        System.assertEquals('Open - Not Contacted', pendingLead.Status);

        Opportunity opp = [SELECT StageName FROM Opportunity WHERE Id = :reg.Opportunity__c];
        System.assertEquals('Open', opp.StageName);

        List<ProcessInstance> approvals = [
            SELECT Id, Status FROM ProcessInstance
            WHERE TargetObjectId = :reg.Id
        ];
        System.assertEquals(1, approvals.size(),
            'Scenario 3: An approval process should have been submitted');
        System.assertEquals('Pending', approvals[0].Status);

        Event__c updatedEvt = [SELECT Remaining_Seats__c FROM Event__c WHERE Id = :evt.Id];
        System.assertEquals(0, updatedEvt.Remaining_Seats__c);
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

        Event__c evt = [SELECT Id FROM Event__c
                        WHERE Name = 'Salesforce Summit 2027' LIMIT 1];

        Map<String, Object> data = buildWizardData(evt.Id, 'dedupe', null);

        Test.startTest();
        String result = EventController.registerCandidate(data);
        Test.stopTest();

        System.assertEquals('Confirmed', result);

        Registration__c reg = [SELECT Contact__c FROM Registration__c
                               WHERE Event__c = :evt.Id LIMIT 1];
        System.assertEquals(existingContact.Id, reg.Contact__c,
            'Should reuse the existing Contact');

        List<Contact> allContacts = [SELECT Id FROM Contact WHERE Email = 'dedupe@test.example.com'];
        System.assertEquals(1, allContacts.size(),
            'Should NOT create a duplicate Contact');
    }

    @isTest
    static void testRepeatEmail_ConvertedLeadAndExistingRegistration() {
        Event__c evt1 = [SELECT Id FROM Event__c WHERE Name = 'Salesforce Summit 2027' LIMIT 1];
        Event__c evt2 = new Event__c(
            Name                      = 'Second Open Event',
            Start_DateTime__c         = DateTime.now().addDays(20),
            Remaining_Seats__c        = 5,
            Allow_Special_Requests__c = false
        );
        insert evt2;

        // First registration converts Lead and creates Contact + Registration__c
        Id lead1 = EventController.saveEarlyLead(buildLeadData('repeat'));
        String res1 = EventController.registerCandidate(buildWizardData(evt1.Id, 'repeat', lead1));
        System.assertEquals('Confirmed', res1);

        Test.startTest();
        // Re-open site with same email: saveEarlyLead must not fail on duplicate rules
        Id lead2 = EventController.saveEarlyLead(buildLeadData('repeat'));
        // Re-registering for same event updates existing Registration__c without DUPLICATE_VALUE
        String resSame = EventController.registerCandidate(buildWizardData(evt1.Id, 'repeat', lead2));
        // Registering for a different event handles Email_ID__c uniqueness without DUPLICATE_VALUE
        String resDiff = EventController.registerCandidate(buildWizardData(evt2.Id, 'repeat', lead2));
        Test.stopTest();

        System.assertEquals('Confirmed', resSame);
        System.assertEquals('Confirmed', resDiff);

        List<Contact> contacts = [SELECT Id FROM Contact WHERE Email = 'repeat@test.example.com'];
        System.assertEquals(1, contacts.size(), 'Repeat email must reuse the single Contact');
    }
}
