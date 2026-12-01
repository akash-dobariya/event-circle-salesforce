/**
 * EventController.cls
 * ───────────────────
 * Apex controller for the registrationWizard LWC.
 *
 * Uses `without sharing` because Experience Cloud Guest Users have Private OWD
 * and cannot query/update/convert a Lead created in a previous transaction
 * (Step 2 -> Step 3) or de-duplicate Contacts under `with sharing`.
 *
 * Three @AuraEnabled methods:
 *   1. getOpenEvents()           — cacheable, returns upcoming open events.
 *   2. saveEarlyLead(data)       — imperative, captures/updates Lead as Open on Step 2→3.
 *   3. registerCandidate(data)   — imperative, creates Registration + Opp and converts Lead
 *                                  only when Confirmed (deferred for Pending Approval / Rejected).
 */
public without sharing class EventController {

    private static final String OPEN_LEAD_STATUS = 'Open - Not Contacted';

    // ═══════════════════════════════════════
    // 1. GET OPEN EVENTS (next 4 months)
    // ═══════════════════════════════════════
    @AuraEnabled(cacheable=true)
    public static List<Event__c> getOpenEvents() {
        DateTime now = DateTime.now();
        DateTime fourMonthsLater = now.addMonths(4);

        return [
            SELECT Id,
                   Name,
                   Start_DateTime__c,
                   Remaining_Seats__c,
                   Allow_Special_Requests__c
            FROM   Event__c
            WHERE  Start_DateTime__c >= :now
            AND    Start_DateTime__c <= :fourMonthsLater
            ORDER BY Start_DateTime__c DESC
        ];
    }

    // ═══════════════════════════════════════
    // 2. SAVE EARLY LEAD (Step 2 -> Step 3)
    // ═══════════════════════════════════════
    /**
     * Captures the registrant as an Open Lead as soon as they finish Step 2
     * and enter the Event Selection page (Step 3). If they abandon the site,
     * they remain in Salesforce as an Open Lead.
     *
     * De-duplicates against existing unconverted Leads by Email.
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
            //    skip creating a duplicate Lead to avoid Lead Duplicate Rule blocks.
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
     * Orchestrates registration for the selected Event:
     *   - Confirmed: Converts Lead -> Contact + Account, creates Opp (Closed Won) & Registration.
     *   - Pending Approval (VIP): Keeps Lead Open (no conversion yet), creates Opp (Open) & Registration,
     *     and submits for approval. Lead converts only upon approval in RegistrationHandler.
     *   - Rejected (Full, no special): Keeps Lead Open, creates Opp (Closed Lost) to log demand,
     *     and returns 'Rejected' without inserting Registration__c.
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
        Id     eventId         = (Id) data.get('eventId');
        Id     leadId          = (data.get('leadId') != null && String.valueOf(data.get('leadId')).trim() != '')
                                 ? (Id) String.valueOf(data.get('leadId'))
                                 : null;

        // ── 1. Query the Event to check seat availability ──
        List<Event__c> events = [
            SELECT Id, Name, Remaining_Seats__c, Allow_Special_Requests__c
            FROM   Event__c
            WHERE  Id = :eventId
            FOR UPDATE
        ];

        if (events.isEmpty()) {
            throw new AuraHandledException('Event not found.');
        }

        Event__c evt = events[0];
        Boolean seatsAvailable = evt.Remaining_Seats__c != null && evt.Remaining_Seats__c > 0;
        Boolean specialAllowed = evt.Allow_Special_Requests__c == true;

        // ── 2. Determine Registration Status & Opportunity Stage ──
        String regStatus;
        String oppStage;

        if (seatsAvailable) {
            regStatus = 'Confirmed';
            oppStage  = 'Closed Won';
        } else if (specialAllowed) {
            regStatus = 'Pending Approval';
            oppStage  = 'Open';
        } else {
            regStatus = 'Rejected';
            oppStage  = 'Closed Lost';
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

        // Ensure an Open Lead exists if no Lead Id was passed (e.g., direct Apex call)
        if (contactId == null && leadId == null) {
            leadId = ensureOpenLead(firstName, lastName, email, phone, jobTitle, company);
        }

        // Only convert Lead when registration is Confirmed!
        // For Pending Approval or Rejected, the Lead MUST remain Open.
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
                Database.LeadConvertResult lcr = convertLeadToContact(newLeadId, null, null);
                contactId = lcr.getContactId();
                accountId = lcr.getAccountId();
            }
        }

        // ── 4. Create Opportunity (always, to track demand/conversion) ──
        Opportunity opp = new Opportunity();
        opp.Name        = lastName + ' — ' + evt.Name;
        opp.AccountId   = accountId; // null if Pending Approval/Rejected without existing Contact
        opp.StageName   = oppStage;
        opp.CloseDate   = Date.today().addDays(30);
        opp.Description = 'Auto-created by Event Registration Wizard';
        insert opp;

        // ── 5. If Rejected (event full, no special requests), return early ──
        // Block_When_Full validation rule prevents inserting Registration__c;
        // Lead remains Open so user can pick another event or be followed up.
        if (regStatus == 'Rejected') {
            return regStatus;
        }

        // ── 6. Create or Update Registration__c (avoid Email_ID__c duplicate error) ──
        String candidateName = ((String.isNotBlank(firstName) ? firstName + ' ' : '') + lastName).trim();
        Registration__c reg;

        List<Registration__c> existingRegs = [
            SELECT Id, Event__c, Status__c, Email_ID__c
            FROM   Registration__c
            WHERE  Email_ID__c = :email
            LIMIT  1
        ];

        if (!existingRegs.isEmpty() && existingRegs[0].Event__c == eventId) {
            // Re-registering for the same event → update existing record
            reg = existingRegs[0];
            reg.Name                   = candidateName;
            reg.Contact__c             = contactId;
            reg.Opportunity__c         = opp.Id;
            reg.Status__c              = regStatus;
            reg.Job_Title__c           = jobTitle;
            reg.Qualification__c       = qualification;
            reg.Years_of_Experience__c = yearsOfExp;
            update reg;
        } else {
            reg = new Registration__c();
            reg.Name                   = candidateName;
            // If Email_ID__c is Unique in Setup and already used on another event,
            // omit Email_ID__c when Contact__c is linked (Flows use Contact__r.Email fallback).
            Boolean emailFieldUnique = Schema.SObjectType.Registration__c.fields.Email_ID__c.isUnique();
            if (existingRegs.isEmpty() || !emailFieldUnique || contactId == null) {
                reg.Email_ID__c = email;
            }
            reg.Contact__c             = contactId;
            reg.Event__c               = eventId;
            reg.Opportunity__c         = opp.Id;
            reg.Status__c              = regStatus;
            reg.Job_Title__c           = jobTitle;
            reg.Qualification__c       = qualification;
            reg.Years_of_Experience__c = yearsOfExp;
            insert reg;
        }

        // ── 7. If Pending Approval, submit for approval if not already submitted by Flow ──
        if (regStatus == 'Pending Approval') {
            List<ProcessInstance> existingApprovals = [
                SELECT Id
                FROM   ProcessInstance
                WHERE  TargetObjectId = :reg.Id
                AND    Status = 'Pending'
                LIMIT  1
            ];
            if (existingApprovals.isEmpty()) {
                Approval.ProcessSubmitRequest approvalReq = new Approval.ProcessSubmitRequest();
                approvalReq.setObjectId(reg.Id);
                approvalReq.setComments('Auto-submitted: event full, special request allowed.');
                Approval.process(approvalReq);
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
