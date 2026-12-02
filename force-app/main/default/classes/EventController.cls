/**
 * EventController.cls
 * ───────────────────
 * Apex controller for the registrationWizard LWC (Standard Objects architecture).
 *
 * Uses `without sharing` because Experience Cloud Guest Users have Private OWD
 * and cannot query/update/convert a Lead created in a previous transaction
 * (Step 2 -> Step 3) or de-duplicate Contacts under `with sharing`.
 *
 * Three @AuraEnabled methods:
 *   1. getOpenEvents()           — cacheable, returns active upcoming Product2 + PricebookEntry options.
 *   2. saveEarlyLead(data)       — imperative, captures/updates Lead as Open on Step 2→3.
 *   3. registerCandidate(data)   — imperative, creates Opportunity + OLI + ContactRole + Quote + Order
 *                                  and converts Lead only when Confirmed (deferred for Pending Approval / Rejected).
 */
public without sharing class EventController {

    private static final String OPEN_LEAD_STATUS = 'Open - Not Contacted';

    // ═══════════════════════════════════════
    // 1. GET OPEN EVENTS (next 4 months)
    // ═══════════════════════════════════════
    @AuraEnabled(cacheable=true)
    public static List<Map<String, Object>> getOpenEvents() {
        DateTime now = DateTime.now();
        DateTime fourMonthsLater = now.addMonths(4);
        Id stdPricebookId = getStandardPricebookId();
        if (stdPricebookId == null) {
            return new List<Map<String, Object>>();
        }

        // Filtering on Start_DateTime__c >= :now excludes standard sample Products with null dates.
        List<PricebookEntry> entries = [
            SELECT Id,
                   Pricebook2Id,
                   UnitPrice,
                   Product2Id,
                   Product2.Name,
                   Product2.Start_DateTime__c,
                   Product2.Remaining_Seats__c,
                   Product2.Allow_Special_Requests__c,
                   Product2.Category__c
            FROM   PricebookEntry
            WHERE  Pricebook2Id = :stdPricebookId
            AND    IsActive = true
            AND    Product2.IsActive = true
            AND    Product2.Start_DateTime__c >= :now
            AND    Product2.Start_DateTime__c <= :fourMonthsLater
            ORDER BY Product2.Start_DateTime__c DESC
        ];

        List<Map<String, Object>> options = new List<Map<String, Object>>();
        for (PricebookEntry pbe : entries) {
            options.add(new Map<String, Object>{
                'Id'                        => pbe.Product2Id,
                'pricebookEntryId'          => pbe.Id,
                'pricebookId'               => pbe.Pricebook2Id,
                'Name'                      => pbe.Product2.Name,
                'Start_DateTime__c'         => pbe.Product2.Start_DateTime__c,
                'Remaining_Seats__c'        => pbe.Product2.Remaining_Seats__c,
                'Allow_Special_Requests__c' => pbe.Product2.Allow_Special_Requests__c,
                'Category__c'               => pbe.Product2.Category__c,
                'unitPrice'                 => pbe.UnitPrice
            });
        }
        return options;
    }

    // ═══════════════════════════════════════
    // 2. SAVE EARLY LEAD (Step 2 -> Step 3)
    // ═══════════════════════════════════════
    /**
     * Captures the registrant as an Open Lead as soon as they finish Step 2
     * and enter the Event Selection page (Step 3). If they abandon the site,
     * they remain in Salesforce as an Open Lead.
     *
     * @param data  Keys: firstName, lastName, email, phone, jobTitle, company
     * @return      Id of the created or updated Lead
     */
    @AuraEnabled
    public static Id saveEarlyLead(Map<String, Object> data) {
        try {
            String firstName = (String) data.get('firstName');
            String lastName  = (String) data.get('lastName');
            String email     = (String) data.get('email');
            String phone     = (String) data.get('phone');
            String jobTitle  = (String) data.get('jobTitle');
            String company   = (String) data.get('company');

            if (String.isBlank(lastName) || String.isBlank(email)) {
                throw new AuraHandledException('Last Name and Email are required.');
            }

            String resolvedCompany = String.isNotBlank(company) ? company : lastName + ' (Individual)';

            Database.DMLOptions dmlOpts = new Database.DMLOptions();
            dmlOpts.DuplicateRuleHeader.allowSave = true;

            // 1. Update existing unconverted Lead if one already exists
            List<Lead> existingLeads = [
                SELECT Id, FirstName, LastName, Email, Phone, Title, Company, Status
                FROM   Lead
                WHERE  Email = :email
                AND    IsConverted = false
                LIMIT  1
            ];

            if (!existingLeads.isEmpty()) {
                Lead targetLead = existingLeads[0];
                targetLead.FirstName = firstName;
                targetLead.LastName  = lastName;
                targetLead.Email     = email;
                targetLead.Phone     = phone;
                targetLead.Title     = jobTitle;
                targetLead.Company   = resolvedCompany;
                targetLead.Status    = OPEN_LEAD_STATUS;
                Database.SaveResult sr = Database.update(targetLead, dmlOpts);
                if (!sr.isSuccess()) {
                    throw new AuraHandledException(sr.getErrors()[0].getMessage());
                }
                return targetLead.Id;
            }

            // 2. If a Contact or Converted Lead already exists for this email,
            //    skip creating a duplicate Lead until Request 1 (Per-Event Leads) is enabled.
            List<Contact> existingContacts = [
                SELECT Id
                FROM   Contact
                WHERE  Email = :email
                LIMIT  1
            ];
            if (!existingContacts.isEmpty()) {
                return null;
            }

            List<Lead> convertedLeads = [
                SELECT Id
                FROM   Lead
                WHERE  Email = :email
                AND    IsConverted = true
                LIMIT  1
            ];
            if (!convertedLeads.isEmpty()) {
                return convertedLeads[0].Id;
            }

            // 3. Brand new email → insert Open Lead (bypassing alert duplicate rules)
            Lead newLead = new Lead();
            newLead.FirstName = firstName;
            newLead.LastName  = lastName;
            newLead.Email     = email;
            newLead.Phone     = phone;
            newLead.Title     = jobTitle;
            newLead.Company   = resolvedCompany;
            newLead.Status    = OPEN_LEAD_STATUS;

            Database.SaveResult insertResult = Database.insert(newLead, dmlOpts);
            if (!insertResult.isSuccess()) {
                throw new AuraHandledException(insertResult.getErrors()[0].getMessage());
            }
            return newLead.Id;
        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    // ═══════════════════════════════════════
    // 3. REGISTER CANDIDATE (Step 3 Submit)
    // ═══════════════════════════════════════
    /**
     * Orchestrates registration for the selected Event (Product2):
     *   - Confirmed: Converts Lead -> Contact + Account, creates Opportunity (Closed Won) +
     *     OLI + ContactRole + Accepted Quote + Activated Order.
     *   - Pending Approval (VIP): Keeps Lead Open, creates Opportunity (Proposal/Price Quote) +
     *     OLI + In Review Quote, and submits Opportunity for VIP Approval.
     *   - Rejected (Full, no special): Keeps Lead Open, creates Closed Lost Opportunity to log demand,
     *     and returns 'Rejected'.
     */
    @AuraEnabled
    public static String registerCandidate(Map<String, Object> data) {
        try {
            String firstName       = (String) data.get('firstName');
            String lastName        = (String) data.get('lastName');
            String email           = (String) data.get('email');
            String phone           = (String) data.get('phone');
            String jobTitle        = (String) data.get('jobTitle');
            String qualification   = (String) data.get('qualification');
            String company         = (String) data.get('company');
            Object yearsRaw        = data.get('yearsOfExperience');
            Decimal yearsOfExp     = (yearsRaw != null && String.valueOf(yearsRaw).trim() != '')
                                     ? Decimal.valueOf(String.valueOf(yearsRaw))
                                     : null;
            Id     productId       = (Id) data.get('eventId');
            Id     leadId          = (data.get('leadId') != null && String.valueOf(data.get('leadId')).trim() != '')
                                     ? (Id) String.valueOf(data.get('leadId'))
                                     : null;

            // ── 1. Lock the Event Product2 & fetch its active Standard PricebookEntry ──
            List<Product2> products = [
                SELECT Id, Name, Remaining_Seats__c, Total_Registrations__c, Allow_Special_Requests__c
                FROM   Product2
                WHERE  Id = :productId
                AND    IsActive = true
                FOR UPDATE
            ];

            if (products.isEmpty()) {
                throw new AuraHandledException('Event not found or inactive.');
            }

            Id stdPricebookId = getStandardPricebookId();
            List<PricebookEntry> priceEntries = stdPricebookId == null
                ? new List<PricebookEntry>()
                : [
                    SELECT Id, Pricebook2Id, UnitPrice
                    FROM   PricebookEntry
                    WHERE  Product2Id = :productId
                    AND    Pricebook2Id = :stdPricebookId
                    AND    IsActive = true
                    LIMIT  1
                ];

            if (priceEntries.isEmpty()) {
                throw new AuraHandledException('No active Standard Price Book entry configured for this event.');
            }

            Product2 evt = products[0];
            PricebookEntry pbe = priceEntries[0];

            Boolean seatsAvailable = evt.Remaining_Seats__c != null && evt.Remaining_Seats__c > 0;
            Boolean specialAllowed = evt.Allow_Special_Requests__c == true;

            // ── 2. Determine Registration Status & Opportunity Stage ──
            String regStatus;
            String oppRegStatus;
            String oppStage;

            if (seatsAvailable) {
                regStatus    = 'Confirmed';
                oppRegStatus = 'Confirmed';
                oppStage     = 'Closed Won';
            } else if (specialAllowed) {
                regStatus    = 'Pending Approval';
                oppRegStatus = 'Pending_Approval';
                oppStage     = 'Proposal/Price Quote';
            } else {
                regStatus    = 'Rejected';
                oppRegStatus = 'Rejected';
                oppStage     = 'Closed Lost';
            }

            // ── 3. Contact de-duplication & conditional Lead conversion ──
            Id contactId;
            Id accountId;

            List<Contact> existingContacts = [
                SELECT Id, AccountId
                FROM   Contact
                WHERE  Email = :email
                LIMIT  1
            ];

            if (!existingContacts.isEmpty()) {
                contactId = existingContacts[0].Id;
                accountId = existingContacts[0].AccountId;
            }

            if (contactId == null && leadId == null) {
                leadId = ensureOpenLead(firstName, lastName, email, phone, jobTitle, company);
            }

            // Stamp the chosen Event Product onto the open Lead before conversion/deferral
            if (leadId != null) {
                Database.DMLOptions dmlOpts = new Database.DMLOptions();
                dmlOpts.DuplicateRuleHeader.allowSave = true;
                Database.update(new Lead(Id = leadId, Event_Product__c = evt.Id), dmlOpts);
            }

            if (regStatus == 'Confirmed') {
                if (leadId != null) {
                    List<Lead> leads = [
                        SELECT Id, IsConverted, ConvertedContactId, ConvertedAccountId
                        FROM   Lead
                        WHERE  Id = :leadId
                        LIMIT  1
                    ];
                    if (!leads.isEmpty()) {
                        if (leads[0].IsConverted) {
                            if (contactId == null) {
                                contactId = leads[0].ConvertedContactId;
                                accountId = leads[0].ConvertedAccountId;
                            }
                        } else {
                            Database.LeadConvertResult lcr = convertLeadToContact(leadId, contactId, accountId);
                            contactId = lcr.getContactId();
                            accountId = lcr.getAccountId();
                        }
                    }
                }
                if (contactId == null) {
                    Id newLeadId = ensureOpenLead(firstName, lastName, email, phone, jobTitle, company);
                    Database.DMLOptions dmlOpts = new Database.DMLOptions();
                    dmlOpts.DuplicateRuleHeader.allowSave = true;
                    Database.update(new Lead(Id = newLeadId, Event_Product__c = evt.Id), dmlOpts);
                    Database.LeadConvertResult lcr = convertLeadToContact(newLeadId, null, null);
                    contactId = lcr.getContactId();
                    accountId = lcr.getAccountId();
                }
            }

            // ── 4. Create Unified Event Registration Opportunity ──
            String candidateName = ((String.isNotBlank(firstName) ? firstName + ' ' : '') + lastName).trim();

            Opportunity opp = new Opportunity();
            opp.Name                   = candidateName + ' — ' + evt.Name;
            opp.AccountId              = accountId; // null if Pending Approval/Rejected without existing Contact
            opp.StageName              = oppStage;
            opp.CloseDate              = Date.today().addDays(30);
            opp.Pricebook2Id           = pbe.Pricebook2Id;
            opp.Event_Product__c       = evt.Id;
            opp.Registration_Status__c = oppRegStatus;
            opp.Email_ID__c            = email;
            opp.Job_Title__c           = jobTitle;
            opp.Qualification__c       = qualification;
            opp.Years_of_Experience__c = yearsOfExp;
            opp.Show_on_Account__c     = false; // Prevent sync_and_send_email Flow from firing
            opp.Description            = 'Auto-created by Event Registration Wizard';
            insert opp;

            // ── 5. If Rejected (event full, no special requests), return early after logging demand ──
            if (regStatus == 'Rejected') {
                return regStatus;
            }

            // ── 6. Link Attendee Contact Role & OpportunityLineItem ──
            if (contactId != null) {
                insert new OpportunityContactRole(
                    OpportunityId = opp.Id,
                    ContactId     = contactId,
                    Role          = 'Attendee',
                    IsPrimary     = true
                );
            }

            // Bypass capacity guard here since Product2 was already locked FOR UPDATE above
            // and OpportunityTrigger already decremented Remaining_Seats__c on Confirmed insert.
            OpportunityRegistrationHandler.bypassLineItemGuard = true;
            try {
                insert new OpportunityLineItem(
                    OpportunityId    = opp.Id,
                    PricebookEntryId = pbe.Id,
                    Quantity         = 1,
                    UnitPrice        = pbe.UnitPrice
                );
            } finally {
                OpportunityRegistrationHandler.bypassLineItemGuard = false;
            }

            // ── 7. Create Quote + QuoteLineItem ──
            Quote qt = new Quote(
                OpportunityId = opp.Id,
                Name          = opp.Name + ' Quote',
                Pricebook2Id  = pbe.Pricebook2Id,
                Status        = (regStatus == 'Confirmed') ? 'Accepted' : 'In Review'
            );
            insert qt;

            insert new QuoteLineItem(
                QuoteId          = qt.Id,
                PricebookEntryId = pbe.Id,
                Quantity         = 1,
                UnitPrice        = pbe.UnitPrice
            );

            // ── 8. Create Order + OrderItem when Confirmed and AccountId is present ──
            // Orders require AccountId; Pending Approval Orders are created upon VIP approval.
            if (regStatus == 'Confirmed' && accountId != null) {
                Order ord = new Order(
                    AccountId     = accountId,
                    OpportunityId = opp.Id,
                    EffectiveDate = Date.today(),
                    Pricebook2Id  = pbe.Pricebook2Id,
                    Status        = 'Draft'
                );
                insert ord;

                insert new OrderItem(
                    OrderId          = ord.Id,
                    PricebookEntryId = pbe.Id,
                    Quantity         = 1,
                    UnitPrice        = pbe.UnitPrice
                );

                ord.Status = 'Activated';
                update ord;
            }

            // ── 9. If Pending Approval, submit Opportunity for approval if an active process exists ──
            if (regStatus == 'Pending Approval') {
                List<ProcessDefinition> activeProcesses = [
                    SELECT Id
                    FROM   ProcessDefinition
                    WHERE  TableEnumOrId = 'Opportunity'
                    AND    State = 'Active'
                    LIMIT  1
                ];
                if (!activeProcesses.isEmpty()) {
                    List<ProcessInstance> existingApprovals = [
                        SELECT Id
                        FROM   ProcessInstance
                        WHERE  TargetObjectId = :opp.Id
                        AND    Status = 'Pending'
                        LIMIT  1
                    ];
                    if (existingApprovals.isEmpty()) {
                        Approval.ProcessSubmitRequest approvalReq = new Approval.ProcessSubmitRequest();
                        approvalReq.setObjectId(opp.Id);
                        approvalReq.setComments('Auto-submitted: event full, special request allowed.');
                        Approval.process(approvalReq);
                    }
                }
            }

            return regStatus;
        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (Exception e) {
            throw new AuraHandledException(e.getMessage());
        }
    }

    // ═══════════════════════════════════════
    // HELPERS
    // ═══════════════════════════════════════
    private static Id getStandardPricebookId() {
        if (Test.isRunningTest()) {
            return Test.getStandardPricebookId();
        }
        List<Pricebook2> pbs = [
            SELECT Id
            FROM   Pricebook2
            WHERE  IsStandard = true
            AND    IsActive = true
            LIMIT  1
        ];
        return pbs.isEmpty() ? null : pbs[0].Id;
    }

    private static Id ensureOpenLead(
        String firstName,
        String lastName,
        String email,
        String phone,
        String jobTitle,
        String company
    ) {
        Map<String, Object> leadData = new Map<String, Object>{
            'firstName' => firstName,
            'lastName'  => lastName,
            'email'     => email,
            'phone'     => phone,
            'jobTitle'  => jobTitle,
            'company'   => company
        };
        return saveEarlyLead(leadData);
    }

    private static Database.LeadConvertResult convertLeadToContact(
        Id leadId,
        Id existingContactId,
        Id existingAccountId
    ) {
        Database.LeadConvert lc = new Database.LeadConvert();
        lc.setLeadId(leadId);
        lc.setDoNotCreateOpportunity(true);
        lc.setConvertedStatus(getConvertedLeadStatus());
        lc.setBypassAccountDedupeCheck(true);
        lc.setBypassContactDedupeCheck(true);
        if (existingContactId != null && existingAccountId != null) {
            lc.setContactId(existingContactId);
            lc.setAccountId(existingAccountId);
        }
        Database.LeadConvertResult lcr = Database.convertLead(lc);
        if (!lcr.isSuccess()) {
            throw new AuraHandledException(
                'Lead conversion failed: ' + lcr.getErrors()[0].getMessage()
            );
        }
        return lcr;
    }

    private static String getConvertedLeadStatus() {
        LeadStatus convertedStatus = [
            SELECT MasterLabel
            FROM   LeadStatus
            WHERE  IsConverted = true
            LIMIT  1
        ];
        return convertedStatus.MasterLabel;
    }
}
