/**
 * registrationWizard.js
 * ─────────────────────
 * Controller for the 3-step Event Registration wizard + confirmation screen.
 * Built for Experience Cloud LWR sites.
 *
 * LWR COMPATIBILITY NOTES
 *   • No ShowToastEvent (uses inline notification banner).
 *   • No lightning-card, lightning-progress-indicator, or lightning-badge.
 *   • Calls saveEarlyLead() when transitioning Step 2 → Step 3 so interested
 *     users are captured as Open Leads even if they abandon on Step 3.
 */
import { LightningElement, wire, track } from "lwc";
import { refreshApex } from "@salesforce/apex";
import getOpenEvents from "@salesforce/apex/EventController.getOpenEvents";
import saveEarlyLead from "@salesforce/apex/EventController.saveEarlyLead";
import registerCandidate from "@salesforce/apex/EventController.registerCandidate";

export default class RegistrationWizard extends LightningElement {
  // Step tracking ("1", "2", "3", "done")
  @track currentStep = "1";
  @track leadId = null;

  // Step 1 — Personal
  @track firstName = "";
  @track lastName = "";
  @track email = "";
  @track phone = "";

  // Step 2 — Professional
  @track jobTitle = "";
  @track qualification = "";
  @track company = "";
  @track yearsOfExperience = null;

  // Step 3 — Event + Search/Filter
  @track selectedEventId = null;
  @track searchQuery = "";
  @track activeFilter = "all";
  @track isSavingLead = false;
  @track isSubmitting = false;

  // Step 4 — Confirmation summary state
  @track submissionOutcome = "";
  @track submittedEventName = "";
  @track submittedEventDate = null;
  @track submittedEventPrice = "";

  // Inline toast banner
  @track toastVisible = false;
  @track toastMessage = "";
  @track toastVariant = "success";
  _toastTimer = null;

  // Events data
  @track events = [];
  @track eventError;
  @track isLoadingEvents = true;
  _wiredEventsResult;

  @wire(getOpenEvents)
  wiredEvents(result) {
    this._wiredEventsResult = result;
    const { data, error } = result;
    this.isLoadingEvents = false;
    if (data) {
      this.events = data;
      this.eventError = undefined;
    } else if (error) {
      this.eventError = error;
      this.events = [];
    }
  }

  // Computed — step visibility
  get isStep1() {
    return this.currentStep === "1";
  }
  get isStep2() {
    return this.currentStep === "2";
  }
  get isStep3() {
    return this.currentStep === "3";
  }
  get isSubmitted() {
    return this.currentStep === "done";
  }

  get isStep1Current() {
    return this.currentStep === "1";
  }
  get isStep2NavDisabled() {
    return this.currentStep === "1" || this.currentStep === "2";
  }
  get step1AriaCurrent() {
    return this.isStep1 ? "step" : "false";
  }
  get step2AriaCurrent() {
    return this.isStep2 ? "step" : "false";
  }
  get step3AriaCurrent() {
    return this.isStep3 ? "step" : "false";
  }

  // Computed — stepper classes
  get step1NodeClass() {
    const step = parseInt(this.currentStep, 10);
    if (step > 1) return "stepper__node stepper__node--done";
    return "stepper__node stepper__node--active";
  }
  get step2NodeClass() {
    const step = parseInt(this.currentStep, 10);
    if (step > 2) return "stepper__node stepper__node--done";
    if (step === 2) return "stepper__node stepper__node--active";
    return "stepper__node";
  }
  get step3NodeClass() {
    const step = parseInt(this.currentStep, 10);
    return step === 3
      ? "stepper__node stepper__node--active"
      : "stepper__node";
  }
  get step1LabelClass() {
    return this.isStep1
      ? "stepper__label stepper__label--active"
      : "stepper__label";
  }
  get step2LabelClass() {
    return this.isStep2
      ? "stepper__label stepper__label--active"
      : "stepper__label";
  }
  get step3LabelClass() {
    return this.isStep3
      ? "stepper__label stepper__label--active"
      : "stepper__label";
  }
  get connector1Class() {
    const step = parseInt(this.currentStep, 10);
    return step >= 2
      ? "stepper__connector stepper__connector--active"
      : "stepper__connector";
  }
  get connector2Class() {
    const step = parseInt(this.currentStep, 10);
    return step >= 3
      ? "stepper__connector stepper__connector--active"
      : "stepper__connector";
  }

  get isStep1Done() {
    return parseInt(this.currentStep, 10) > 1;
  }
  get isStep2Done() {
    return parseInt(this.currentStep, 10) > 2;
  }

  // Computed — attendee summary
  get attendeeFullName() {
    return `${(this.firstName || "").trim()} ${(this.lastName || "").trim()}`.trim();
  }
  get attendeeInitials() {
    const f = (this.firstName || "").trim().charAt(0);
    const l = (this.lastName || "").trim().charAt(0);
    return (f + l).toUpperCase() || "U";
  }

  // Computed — inline toast CSS class
  get toastClass() {
    const base = "custom-toast";
    if (this.toastVariant === "error") return `${base} custom-toast--error`;
    if (this.toastVariant === "info") return `${base} custom-toast--info`;
    return `${base} custom-toast--success`;
  }

  // Computed — event card view-models
  get eventCards() {
    if (!this.events || this.events.length === 0) return [];

    return this.events.map((evt) => {
      const seats = evt.Remaining_Seats__c != null ? evt.Remaining_Seats__c : 0;
      const isFull = seats <= 0;
      const allowSpecial = evt.Allow_Special_Requests__c === true;
      const isDisabled = isFull && !allowSpecial;
      const isSelected = this.selectedEventId === evt.Id;

      let cardClass = "event-card";
      if (isSelected) {
        cardClass += " event-card--selected";
      }
      if (isDisabled) {
        cardClass += " event-card--disabled";
      }

      let badgeClass = "status-pill status-pill--available";
      let badgeLabel =
        seats === 1 ? "1 seat left" : `${seats} seats left`;
      let hintLabel = "Instant confirmation";

      if (isFull && allowSpecial) {
        badgeClass = "status-pill status-pill--vip";
        badgeLabel = "Full · VIP Request";
        hintLabel = "Coordinator approval";
      } else if (isFull) {
        badgeClass = "status-pill status-pill--full";
        badgeLabel = "Sold Out";
        hintLabel = "Unavailable";
      }

      const price = evt.unitPrice != null ? Number(evt.unitPrice) : 0;
      const isFree = price <= 0;
      const priceLabel = isFree ? "Free" : this.formatPrice(price);
      const priceBadgeClass = isFree
        ? "price-pill price-pill--free"
        : "price-pill price-pill--paid";

      return {
        ...evt,
        isFull,
        isDisabled,
        isSelected,
        allowSpecial,
        cardClass,
        badgeClass,
        badgeLabel,
        hintLabel,
        priceLabel,
        priceBadgeClass,
        tabIndex: isDisabled ? "-1" : "0",
        radioClass: isSelected ? "radio-dot radio-dot--selected" : "radio-dot",
      };
    });
  }

  get filteredEventCards() {
    const query = (this.searchQuery || "").trim().toLowerCase();
    return this.eventCards.filter((evt) => {
      if (query && !(evt.Name || "").toLowerCase().includes(query)) {
        return false;
      }
      if (this.activeFilter === "open") {
        return !evt.isFull;
      }
      if (this.activeFilter === "vip") {
        return evt.isFull && evt.allowSpecial;
      }
      return true;
    });
  }

  get hasEvents() {
    return !this.isLoadingEvents && !this.eventError && this.eventCards.length > 0;
  }

  get totalEventCount() {
    return this.eventCards.length;
  }
  get openEventCount() {
    return this.eventCards.filter((e) => !e.isFull).length;
  }
  get vipEventCount() {
    return this.eventCards.filter((e) => e.isFull && e.allowSpecial).length;
  }

  get filterAllClass() {
    return this.activeFilter === "all"
      ? "filter-pill filter-pill--active"
      : "filter-pill";
  }
  get filterOpenClass() {
    return this.activeFilter === "open"
      ? "filter-pill filter-pill--active"
      : "filter-pill";
  }
  get filterVipClass() {
    return this.activeFilter === "vip"
      ? "filter-pill filter-pill--active"
      : "filter-pill";
  }

  get noEventsAvailable() {
    return (
      !this.isLoadingEvents &&
      !this.eventError &&
      (!this.events || this.events.length === 0)
    );
  }

  get noFilteredEvents() {
    return this.hasEvents && this.filteredEventCards.length === 0;
  }

  get selectedEventCard() {
    if (!this.selectedEventId) return null;
    return this.eventCards.find((c) => c.Id === this.selectedEventId) || null;
  }

  get selectedEventIsVip() {
    const card = this.selectedEventCard;
    return Boolean(card && card.isFull && card.allowSpecial);
  }

  get nextButtonLabel() {
    return this.isStep2 ? "Save & Choose Event" : "Continue";
  }

  get submitButtonLabel() {
    return this.selectedEventIsVip
      ? "Submit VIP Request"
      : "Complete Registration";
  }

  get isNextDisabled() {
    return this.isSavingLead;
  }

  get isSubmitDisabled() {
    return !this.selectedEventId || this.isSubmitting;
  }

  get isBusy() {
    return this.isSavingLead || this.isSubmitting;
  }

  get busyMessage() {
    return this.isSavingLead
      ? "Saving your details..."
      : "Completing your registration...";
  }

  // Confirmation computed getters
  get isConfirmedOutcome() {
    return this.submissionOutcome === "Confirmed";
  }
  get confirmationIconClass() {
    return this.isConfirmedOutcome
      ? "confirmation-icon confirmation-icon--success"
      : "confirmation-icon confirmation-icon--vip";
  }
  get confirmationTitle() {
    return this.isConfirmedOutcome
      ? "You're Confirmed!"
      : "VIP Request Submitted";
  }
  get confirmationSubtitle() {
    return this.isConfirmedOutcome
      ? "Your seat is locked in. We've sent a confirmation email with your booking reference."
      : "This event is currently full, so your special request has been sent to our Event Coordinator for review.";
  }
  get confirmationStatusPillClass() {
    return this.isConfirmedOutcome
      ? "status-pill status-pill--available"
      : "status-pill status-pill--vip";
  }

  // Step 1 handlers
  handleFirstName(e) {
    this.firstName = e.target.value;
  }
  handleLastName(e) {
    this.lastName = e.target.value;
  }
  handleEmail(e) {
    this.email = e.target.value;
  }
  handlePhone(e) {
    this.phone = e.target.value;
  }

  // Step 2 handlers
  handleJobTitle(e) {
    this.jobTitle = e.target.value;
  }
  handleQualification(e) {
    this.qualification = e.target.value;
  }
  handleCompany(e) {
    this.company = e.target.value;
  }
  handleYearsOfExperience(e) {
    this.yearsOfExperience = e.target.value;
  }

  // Step 3 search & filter handlers
  handleSearchInput(e) {
    this.searchQuery = e.target.value;
  }
  handleFilterChange(e) {
    this.activeFilter = e.currentTarget.dataset.filter;
  }
  handleClearFilters() {
    this.searchQuery = "";
    this.activeFilter = "all";
  }

  // Step 3 event selection (click + keyboard)
  handleEventSelect(event) {
    this.selectEventById(event.currentTarget.dataset.id);
  }

  handleEventKeyDown(event) {
    if (event.key === "Enter" || event.key === " ") {
      event.preventDefault();
      this.selectEventById(event.currentTarget.dataset.id);
    }
  }

  selectEventById(eventId) {
    const card = this.eventCards.find((c) => c.Id === eventId);
    if (card && card.isDisabled) {
      return;
    }
    this.selectedEventId = eventId;
  }

  // Enter-to-continue on Steps 1 & 2
  handleFormKeyUp(event) {
    if (event.key === "Enter" && !this.isBusy) {
      this.handleNext();
    }
  }

  // Stepper jump-back navigation
  handleStepClick(event) {
    const targetStep = event.currentTarget.dataset.step;
    const targetNum = parseInt(targetStep, 10);
    const currentNum = parseInt(this.currentStep, 10);
    if (!Number.isNaN(targetNum) && targetNum < currentNum && !this.isBusy) {
      this.currentStep = targetStep;
    }
  }

  handleEditDetails() {
    if (!this.isBusy) {
      this.currentStep = "1";
    }
  }

  // Navigation
  async handleNext() {
    const inputs = [...this.template.querySelectorAll("lightning-input")];
    const allValid = inputs.reduce((valid, input) => {
      input.reportValidity();
      return valid && input.checkValidity();
    }, true);

    if (!allValid) {
      return;
    }

    // Trim core text values cleanly
    this.firstName = (this.firstName || "").trim();
    this.lastName = (this.lastName || "").trim();
    this.email = (this.email || "").trim();
    this.company = (this.company || "").trim();

    const step = parseInt(this.currentStep, 10);
    if (step === 1) {
      this.currentStep = "2";
      return;
    }

    if (step === 2) {
      // Save Lead as Open when entering Step 3 (Event Selection)
      this.isSavingLead = true;
      try {
        const leadData = {
          firstName: this.firstName,
          lastName: this.lastName,
          email: this.email,
          phone: (this.phone || "").trim(),
          jobTitle: (this.jobTitle || "").trim(),
          company: this.company,
        };
        this.leadId = await saveEarlyLead({ data: leadData });
        this.currentStep = "3";
      } catch (error) {
        this.showToast(this.extractErrorMessage(error), "error");
      } finally {
        this.isSavingLead = false;
      }
    }
  }

  handleBack() {
    const step = parseInt(this.currentStep, 10);
    if (step > 1) {
      this.currentStep = String(step - 1);
    }
  }

  // Submit
  async handleSubmit() {
    if (!this.selectedEventId) {
      this.showToast("Please select an event first.", "error");
      return;
    }

    const chosenCard = this.selectedEventCard;
    this.isSubmitting = true;

    const data = {
      firstName: this.firstName,
      lastName: this.lastName,
      email: this.email,
      phone: (this.phone || "").trim(),
      jobTitle: (this.jobTitle || "").trim(),
      qualification: (this.qualification || "").trim(),
      company: this.company,
      yearsOfExperience: this.yearsOfExperience,
      eventId: this.selectedEventId,
      leadId: this.leadId,
    };

    try {
      const result = await registerCandidate({ data });

      if (result === "Confirmed" || result === "Pending Approval") {
        this.submissionOutcome = result;
        this.submittedEventName = chosenCard ? chosenCard.Name : "Selected Event";
        this.submittedEventDate = chosenCard ? chosenCard.Start_DateTime__c : null;
        this.submittedEventPrice = chosenCard ? chosenCard.priceLabel : "";
        this.currentStep = "done";
        this.closeToast();
        if (this._wiredEventsResult) {
          await refreshApex(this._wiredEventsResult);
        }
      } else if (result === "Rejected") {
        this.showToast(
          "This event just filled up. Please choose another event.",
          "error"
        );
        this.selectedEventId = null;
        if (this._wiredEventsResult) {
          await refreshApex(this._wiredEventsResult);
        }
      }
    } catch (error) {
      this.showToast(this.extractErrorMessage(error), "error");
    } finally {
      this.isSubmitting = false;
    }
  }

  handleRegisterAnotherSameDetails() {
    this.selectedEventId = null;
    this.submissionOutcome = "";
    this.submittedEventName = "";
    this.submittedEventDate = null;
    this.submittedEventPrice = "";
    this.currentStep = "3";
  }

  handleStartFresh() {
    this.resetForm();
  }

  formatPrice(amount) {
    try {
      const decimals = Number.isInteger(amount) ? 0 : 2;
      return new Intl.NumberFormat("en-IN", {
        style: "currency",
        currency: "INR",
        minimumFractionDigits: decimals,
        maximumFractionDigits: decimals,
      }).format(amount);
    } catch {
      return `₹${amount}`;
    }
  }

  extractErrorMessage(error) {
    if (!error) return "An unexpected error occurred.";
    if (error.body) {
      if (Array.isArray(error.body) && error.body.length > 0) {
        return error.body.map((e) => e.message).join(", ");
      }
      if (error.body.message) {
        return error.body.message;
      }
      if (error.body.pageErrors && error.body.pageErrors.length > 0) {
        return error.body.pageErrors[0].message;
      }
      if (error.body.fieldErrors) {
        const keys = Object.keys(error.body.fieldErrors);
        if (keys.length > 0 && error.body.fieldErrors[keys[0]].length > 0) {
          return error.body.fieldErrors[keys[0]][0].message;
        }
      }
    }
    return error.message || "An unexpected error occurred.";
  }

  // Inline toast
  showToast(message, variant) {
    if (this._toastTimer) {
      // eslint-disable-next-line @lwc/lwc/no-async-operation
      clearTimeout(this._toastTimer);
    }

    this.toastMessage = message;
    this.toastVariant = variant;
    this.toastVisible = true;

    if (variant !== "error") {
      // eslint-disable-next-line @lwc/lwc/no-async-operation
      this._toastTimer = setTimeout(() => {
        this.toastVisible = false;
      }, 5000);
    }
  }

  closeToast() {
    this.toastVisible = false;
    if (this._toastTimer) {
      clearTimeout(this._toastTimer);
    }
  }

  resetForm() {
    this.currentStep = "1";
    this.leadId = null;
    this.firstName = "";
    this.lastName = "";
    this.email = "";
    this.phone = "";
    this.jobTitle = "";
    this.qualification = "";
    this.company = "";
    this.yearsOfExperience = null;
    this.selectedEventId = null;
    this.searchQuery = "";
    this.activeFilter = "all";
    this.submissionOutcome = "";
    this.submittedEventName = "";
    this.submittedEventDate = null;
    this.submittedEventPrice = "";
  }
}
