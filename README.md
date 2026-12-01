<div align="center">

# Event Circle

### Enterprise Event Registration & Lifecycle Automation for Salesforce

[![Salesforce API](https://img.shields.io/badge/Salesforce%20API-v67.0-00A1E0?style=flat-square&logo=salesforce&logoColor=white)](https://developer.salesforce.com/)
[![Experience Cloud](https://img.shields.io/badge/Experience%20Cloud-LWR%20Ready-4F46E5?style=flat-square)](https://help.salesforce.com/)
[![UI](https://img.shields.io/badge/Frontend-Lightning%20Web%20Components-047857?style=flat-square)](#1-public-attendee-portal-registrationwizard-lwc)
[![Automation](https://img.shields.io/badge/Automation-Apex%20%2B%20Flows%20%2B%20Approvals-B45309?style=flat-square)](#architecture--end-to-end-lifecycle)
[![Live Portal](https://img.shields.io/badge/Live%20Registration-Visit%20Site-10B981?style=flat-square)](https://orgfarm-99b3cc7d49-dev-ed.develop.my.site.com/)

*Built by **EvoqTech** — turning public event sign-ups into clean, deduplicated CRM pipeline with zero manual administration.*

**[Open Live Event Registration Portal →](https://orgfarm-99b3cc7d49-dev-ed.develop.my.site.com/)**

</div>

---

## Product Overview

**Event Circle** is a native Salesforce application engineered to make event registration effortless for attendees while giving internal teams complete, hands-free control over seat inventory, lead capture, VIP waitlists, communications, and analytics.

Instead of stitching together external form tools, manual CSV imports, and disconnected approval emails, Event Circle executes the entire event lifecycle directly inside Salesforce:

| Challenge | How Event Circle Solves It |
| :--- | :--- |
| **Visitor drop-offs go untracked** | Captures an `Open - Not Contacted` Lead (`saveEarlyLead`) the moment a visitor advances from Step 2 to Step 3 — even if they leave before choosing an event. |
| **Overselling & race conditions** | Locks `Event__c` records (`FOR UPDATE`) during registration and approval updates, enforcing capacity with `Block_When_Full` and atomic `Remaining_Seats__c` decrements. |
| **Duplicate Contacts & messy CRM data** | Deduplicates against existing Contacts and unconverted Leads by email before creating records or running `Database.LeadConvert`. |
| **Manual VIP waitlist handling** | Routes full-capacity special requests (`Allow_Special_Requests__c`) into `VIP_Approval`, deferring Lead conversion and Opportunity closing until an approver decides. |
| **Disconnected attendee updates** | Triggers branded status emails with `REG-xxxxxx` booking references and dispatches scheduled 24-hour event reminders automatically. |

---

## Core Product Modules

### 1. Public Attendee Portal (`registrationWizard` LWC)
> **Live Deployment:** https://orgfarm-99b3cc7d49-dev-ed.develop.my.site.com/

Designed specifically for **Experience Cloud LWR** sites with a modern, mobile-first layout (`100dvh` edge-to-edge on mobile, centered card on desktop):
- **3-Step Guided Flow:** Personal Info → Professional Background → Event Selection, followed by a dedicated **Confirmation View**.
- **Smart Event Discovery:** Live search by event name, quick status filter pills (*All*, *Open*, *VIP Waitlist*), shimmer loading skeletons, and keyboard-accessible event cards.
- **Contextual VIP Guidance:** Automatically adapts button labels (*Complete Registration* vs. *Submit VIP Request*) and explains approval waitlists before submission.
- **Frictionless Repeat Bookings:** Confirmation screen lets attendees register for another event with pre-filled details (`refreshApex` updates seat counts immediately) or start a fresh session.

### 2. Automated CRM & Capacity Engine (Apex + Trigger)
- **`EventController.cls` (`without sharing`):** Powers `getOpenEvents()` (upcoming events within the next 4 months), `saveEarlyLead()`, and `registerCandidate()` cleanly for Guest Users across Private OWD settings.
- **`RegistrationTrigger.trigger` & `RegistrationHandler.cls`:** Implements the single-trigger-per-object pattern with static recursion guards (`hasRun`, `bypassTrigger`) to handle bulk seat decrements on `Confirmed` inserts and deferred Lead conversion + Opportunity updates on `Approved` / `Rejected` transitions.

### 3. VIP Waitlist Governance (`VIP_Approval`)
- Automatically submits `Registration__c` records with `Status__c = 'Pending Approval'` when an event is full and `Allow_Special_Requests__c = true`.
- Uses **First-Response** approval routing (`Event_Owner_Approval`), locks approved records (`finalApprovalRecordLock = true`), and triggers field updates (`Set_Status_Approved` / `Set_Status_Rejected`) that drive downstream Apex & Flow automation.

### 4. Automated Communications Suite (Flows)
| Flow | Trigger | Responsibility |
| :--- | :--- | :--- |
| **`Status_Updation_Email`** | `Registration__c` Create / Update (`Status__c` change) | Submits VIP requests to `VIP_Approval`, updates linked `Opportunity` stages, and sends **Confirmed**, **VIP Request Received**, **VIP Approved**, and **Rejected** emails with unique `REG-xxxxxx` booking references. |
| **`event_remainder`** | Daily Scheduled Flow | Identifies `Confirmed` and `Approved` attendees whose event starts within the next 24 hours and sends a personalized reminder email via Org-Wide Email. |
| **`sync_and_send_email`** | `Opportunity` Create / Update (`Show_on_Account__c = true`) | Syncs Opportunity metrics (`Synced_Opp_Name__c`, `Synced_Opp_Stage__c`, `Synced_Opp_Amount__c`, `Synced_Opp_Close_Date__c`) onto the parent Account and notifies Account Contacts. |

### 5. Role-Based Consoles & Full-Width Analytics
Every persona works inside a focused Lightning App with zero clutter:

| Role | Lightning App | Home Experience | Key Capabilities |
| :--- | :--- | :--- | :--- |
| **Attendee / Guest** | Experience Cloud LWR Site | `Event Registration Wizard` | 3-step self-service sign-up, instant confirmation or VIP waitlist submission |
| **Event Organizer** | `Event_Organizer_Console` | `Event_Organizer_Home` (`Event_Organizer_Dashboard`) | Manage `Event__c` capacity, monitor `Confirmed`/`Approved`/`Rejected` metrics, oversubscribed events, and Lead conversion pipeline |
| **Event Approver** | `Event_Approver_Console` | `Event_Approver_Home` (`Event_Approver_Dashboard`) | Review `Pending Approval` VIP requests, monitor approval breakdown, and approve/reject with one click |

Both Home pages use the custom **`FullWidthHomeTemplate`** Aura layout so embedded 12-column dashboards span 100% of the desktop viewport without sidebar compression.

---

## Architecture & End-to-End Lifecycle

```mermaid
flowchart TD
    A["Visitor completes Steps 1 & 2<br/>(Personal + Professional Info)"] --> B["saveEarlyLead()<br/>Upserts Open Lead"]
    B --> C["Step 3: Visitor selects Event<br/>registerCandidate()"]

    C --> D{"Remaining_Seats__c > 0?"}

    D -- Yes --> E["Convert Lead → Contact + Account<br/>Opp: Closed Won | Reg: Confirmed"]
    E --> F["RegistrationHandler decrements seat (-1)<br/>Status_Updation_Email sends pass"]

    D -- "No, Allow_Special_Requests__c = true" --> G["Keep Lead Open<br/>Opp: Open | Reg: Pending Approval"]
    G --> H["Submit to VIP_Approval<br/>Send VIP Received email"]
    H --> I{"Approver Decision"}
    I -- Approved --> J["Convert Lead & link Contact__c<br/>Decrement seat (-1) | Opp: Closed Won<br/>Send VIP Access email"]
    I -- Rejected --> K["Keep Lead Open | Opp: Closed Lost<br/>Send capacity update email"]

    D -- "No, Allow_Special_Requests__c = false" --> L["Block_When_Full prevents Reg insert<br/>Keep Lead Open | Opp: Closed Lost"]
```

---

## Repository Structure

```text
Event_Registration_Project/
├── config/
│   └── project-scratch-def.json             # Scratch org configuration
├── force-app/main/default/
│   ├── applications/                        # Event_Organizer_Console & Event_Approver_Console
│   ├── approvalProcesses/                   # Registration__c.VIP_Approval
│   ├── aura/FullWidthHomeTemplate/          # Full-width single-region Home template
│   ├── classes/
│   │   ├── EventController.cls              # LWC Apex controller (open events, early leads, registration)
│   │   ├── EventControllerTest.cls          # Unit tests covering all 3 booking paths & deduplication
│   │   ├── RegistrationHandler.cls          # Seat decrements & deferred VIP Lead conversion
│   │   └── RegistrationHandlerTest.cls      # Unit tests for bulk inserts, approvals & rejections
│   ├── dashboards/                          # Organizer_Dashboards & Approver_Dashboards
│   ├── flexipages/                          # Event_Organizer_Home & Event_Approver_Home
│   ├── flows/                               # Status_Updation_Email, event_remainder, sync_and_send_email
│   ├── lwc/registrationWizard/              # Responsive 3-step LWR wizard + confirmation screen
│   ├── objects/Registration__c/             # Custom object metadata & Block_When_Full validation rule
│   ├── profiles/                            # Event Organizer & Event Approver profiles
│   ├── reports/                             # Organizer_Reports & Approver_Reports
│   └── triggers/RegistrationTrigger.trigger # Single after-insert / after-update trigger
├── presentation.html                        # Interactive stakeholder overview deck
├── package.json                             # Jest, ESLint, Prettier & Husky tooling
└── sfdx-project.json                        # Salesforce DX manifest (API v67.0)
```

---

## Deployment & Administration Guide

### Prerequisites
- [Salesforce CLI (`sf`)](https://developer.salesforce.com/tools/salesforcecli)
- Salesforce Developer Edition, Sandbox, or Scratch Org with **Experience Cloud** enabled
- *(Optional)* Node.js 18+ for local LWC linting, formatting, and Jest unit testing

### 1. Authenticate & Deploy
```bash
# Authorize target org
sf org login web --alias event-circle --set-default

# Deploy all project metadata
sf project deploy start --source-dir force-app
```

### 2. Verify Apex Test Suite
```bash
sf apex run test --tests EventControllerTest RegistrationHandlerTest --result-format human --wait 10
```

### 3. Org & Experience Cloud Activation Checklist
1. **Experience Cloud LWR Page:** Open **Experience Builder**, drag **Event Registration Wizard** (`registrationWizard`) onto your registration page, set section padding to `0px` for full-screen mobile rendering, and **Publish**.
2. **Guest User Permissions:** Grant the Experience Cloud Guest User profile access to the **`EventController`** Apex class and required read/create permissions on `Event__c`, `Registration__c`, `Lead`, `Contact`, and `Opportunity`.
3. **Approval Process:** Confirm `Registration__c.VIP_Approval` is **Active** in Setup and assign the desired approver user(s) to the `Event Owner Approval` step.
4. **Org-Wide Email Address:** Verify your sender address under **Setup → Organization-Wide Addresses** and match `senderAddress` in `Status_Updation_Email` and `event_remainder`.
5. **User Profiles & Apps:** Assign the **Event Organizer** and **Event Approver** profiles to internal staff.

---

## Local Quality Tooling

```bash
npm install
npm run lint              # ESLint for Aura & LWC JavaScript
npm run test:unit         # sfdx-lwc-jest unit test runner
npm run prettier:verify   # Code formatting check across Apex, LWC, Aura & XML
```
