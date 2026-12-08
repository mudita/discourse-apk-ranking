import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action, get } from "@ember/object";
import SortableColumn from "discourse/components/topic-list/header/sortable-column";
import { ajax } from "discourse/lib/ajax";
import { apiInitializer } from "discourse/lib/api";
import { shortDate } from "discourse/lib/formatter";
import { i18n } from "discourse-i18n";
import ApkComposerFields, {
  clearPendingApkData,
  getPendingApkData,
  triggerValidateAll,
} from "../components/apk-composer-fields";
import ApkInkappsBadge from "../components/apk-inkapps-badge";
import ApkInkappsEditor from "../components/apk-inkapps-editor";
import ApkMmdBadge from "../components/apk-mmd-badge";
import ApkReviewDisplay from "../components/apk-review-display";
import ApkStarRating from "../components/apk-star-rating";
import HelpfulContributionsSwitch from "../components/helpful-contributions-switch";


// Client-side cache: once a user rates a topic, remember it across
// composer re-opens (the server value only updates on full page reload)
const _userRatingsCache = {};

// Plain topic ("info post") mode. It lives on the composer model as apk_info_post, which is saved with the
// draft, so a discussion draft opened again is still a plain topic and never turns into the app form.
// Staff can tick it in the composer; the theme's "New topic" button sets it for members. Always read from the
// model, never from a remembered flag: one composer can replace another without this outlet being rebuilt.
export function getComposerInfoPostMode(model) {
  // read with get(): the field is set with set(), and a plain read would not re-render the composer
  return (
    !!model &&
    get(model, "action") === "createTopic" &&
    get(model, "apk_info_post") === true
  );
}

export default apiInitializer((api) => {
  // Forum 2.0: the Helpful contributions switch in Settings, Account
  api.renderInOutlet("user-preferences-account", HelpfulContributionsSwitch);

  const siteSettings = api.container.lookup("service:site-settings");

  if (!siteSettings.sideloaded_apps_ranking_enabled) {
    return;
  }

  // the plain topic choice is kept in the draft (see getComposerInfoPostMode)
  api.serializeToDraft("apk_info_post");

  const categorySlug = siteSettings.sideloaded_apps_category_slug;

  // ── 1. NAVIGATION TAB ─────────────────────────────
  api.addNavigationBarItem({
    name: "sideloaded-apps",
    displayName: i18n("sideloaded_apps.nav_label"),
    href: `/c/${categorySlug}`,
  });

  // Hide the Sideloaded Apps entry from the homepage `.filter-category-boxes`.
  // The theme connector renders each anchor with a class equal to the category slug.
  if (categorySlug && !document.getElementById("sideloaded-hide-category-box")) {
    const style = document.createElement("style");
    style.id = "sideloaded-hide-category-box";
    style.textContent = `.filter-category-boxes a.${categorySlug} { display: none !important; }`;
    document.head.appendChild(style);
  }

  // ── 2. HOMEPAGE BANNER ─────────────────────────────
  api.renderInOutlet(
    "discovery-above",
    class SideloadedBanner extends Component {
      static shouldRender(args) {
        return args.category?.slug !== categorySlug;
      }

      get categoryUrl() {
        return `/c/${categorySlug}`;
      }

      <template>
        <div class="sideloaded-apps-banner">
          <div class="sideloaded-apps-banner__content">
            <h3 class="sideloaded-apps-banner__title">
              <span
                class="sideloaded-apps-banner__title-line"
              >{{i18n "sideloaded_apps.banner.title_line1"}}</span>
              <span
                class="sideloaded-apps-banner__title-line"
              >{{i18n "sideloaded_apps.banner.title_line2"}}</span>
            </h3>
            <p class="sideloaded-apps-banner__text">{{i18n
                "sideloaded_apps.banner.text"
              }}</p>
            <a
              href={{this.categoryUrl}}
              class="btn btn-primary sideloaded-apps-banner__link"
            >
              {{i18n "sideloaded_apps.banner.cta"}}
            </a>
          </div>
        </div>
      </template>
    }
  );

  // ── 2b. CATEGORY FILTER PILLS ───────────────────────
  const APP_CATEGORIES = [
    "communication",
    "productivity",
    "utilities",
    "tools",
    "health",
    "finance",
    "entertainment",
    "music",
    "navigation",
    "weather",
    "news",
    "education",
    "other",
  ];

  // Every app row carries its category as a class, so the pills filter rows
  // loaded later too ("Load more") and do not depend on a core controller.
  api.registerValueTransformer(
    "topic-list-item-class",
    ({ value, context }) => {
      const cat = context?.topic?.apk_app_category;
      return cat ? [...value, `apk-category--${cat}`] : value;
    }
  );

  api.renderInOutlet(
    "discovery-above",
    class SideloadedCategoryFilter extends Component {
      static shouldRender(args) {
        return args.category?.slug === categorySlug;
      }

      @tracked activeCategory = null;

      willDestroy() {
        super.willDestroy(...arguments);
        this._clearBodyFilterClasses();
      }

      get pills() {
        return APP_CATEGORIES.map((cat) => ({
          key: cat,
          label: i18n(`sideloaded_apps.categories.${cat}`),
          active: this.activeCategory === cat,
        }));
      }

      _clearBodyFilterClasses() {
        document.body.classList.forEach((c) => {
          if (c.startsWith("apk-filter--")) {
            document.body.classList.remove(c);
          }
        });
      }

      @action
      setCategory(cat) {
        this.activeCategory = this.activeCategory === cat ? null : cat;
        this._clearBodyFilterClasses();
        if (this.activeCategory) {
          document.body.classList.add(`apk-filter--${this.activeCategory}`);
        }
      }

      @action
      clearCategory() {
        this.activeCategory = null;
        this._clearBodyFilterClasses();
      }

      <template>
        <div class="sideloaded-category-filter__container">
          <div class="sideloaded-category-filter">
            <button
              type="button"
              class="sideloaded-category-filter__pill
                {{unless this.activeCategory 'active'}}"
              {{on "click" this.clearCategory}}
            >
              {{i18n "sideloaded_apps.categories.all"}}
            </button>
            {{#each this.pills as |pill|}}
              <button
                type="button"
                class="sideloaded-category-filter__pill
                  {{if pill.active 'active'}}"
                {{on "click" (fn this.setCategory pill.key)}}
              >
                {{pill.label}}
              </button>
            {{/each}}
          </div>
        </div>
      </template>
    }
  );

  // ── 3. "NEW REVIEW" BUTTON LABEL ──────────────────
  api.registerValueTransformer("create-topic-label", ({ value }) => {
    const router = api.container.lookup("service:router");
    const category = router.currentRoute?.attributes?.category;

    if (category?.slug === categorySlug) {
      return "sideloaded_apps.new_review";
    }

    return value;
  });

  // In-composer save button label + action title for sideloaded category
  api.customizeComposerText({
    actionTitle(model) {
      const slug = model?.category?.slug || model?.topic?.category?.slug;
      if (slug !== categorySlug) {
        return;
      }
      if (model?.action === "createTopic" && !getComposerInfoPostMode(model)) {
        return i18n("sideloaded_apps.form.title");
      }
    },
    saveLabel(model) {
      const slug = model?.category?.slug || model?.topic?.category?.slug;
      if (slug !== categorySlug) {
        return;
      }
      if (model?.action === "createTopic" && !getComposerInfoPostMode(model)) {
        return "sideloaded_apps.form.submit";
      }
    },
  });

  // ── 4. COMPOSER: Review form for new topics ────────
  api.renderInOutlet(
    "composer-fields",
    class SideloadedComposerOutlet extends Component {
      static shouldRender(args) {
        if (
          args.model?.action === "createTopic" &&
          args.model?.category?.slug === categorySlug
        ) {
          return true;
        }

        if (
          args.model?.action === "reply" &&
          args.model?.topic?.category?.slug === categorySlug
        ) {
          return true;
        }

        return false;
      }

      // The theme's "New topic" button under Questions and discussion opens the composer with
      // apk_info_post set, for members too; a saved draft brings the same value back.
      get isInfoPostMode() {
        return getComposerInfoPostMode(this.args.outletArgs?.model);
      }

      get isNewTopic() {
        return this.args.outletArgs?.model?.action === "createTopic";
      }

      get isStaff() {
        return api.getCurrentUser()?.staff ?? false;
      }

      get isTopicAuthor() {
        const currentUser = api.getCurrentUser();
        const topicUserId =
          this.args.outletArgs?.model?.topic?.user_id ??
          this.args.outletArgs?.model?.topic?.details?.created_by?.id;
        return currentUser && topicUserId && currentUser.id === topicUserId;
      }

      get existingUserRating() {
        const topicId = this.args.outletArgs?.model?.topic?.id;
        if (topicId && _userRatingsCache[topicId]) {
          return _userRatingsCache[topicId];
        }
        return this.args.outletArgs?.model?.topic?.apk_user_rating;
      }

      // Only review topics carry an apk_review; info posts (tutorials/FAQ)
      // must not show the reply rating field.
      get isReviewTopic() {
        return !!this.args.outletArgs?.model?.topic?.apk_review;
      }

      @action
      toggleInfoPostMode(event) {
        const checked = event?.target?.checked ?? !this.isInfoPostMode;
        this.args.outletArgs?.model?.set?.("apk_info_post", checked);
      }

      <template>
        {{#if this.isNewTopic}}
          {{#if this.isStaff}}
            <div class="sideloaded-composer-mode-toggle">
              <label class="sideloaded-composer-mode-toggle__label">
                <input
                  type="checkbox"
                  checked={{this.isInfoPostMode}}
                  {{on "change" this.toggleInfoPostMode}}
                />
                {{i18n "sideloaded_apps.composer.create_info_post"}}
              </label>
            </div>
          {{/if}}
          {{#if this.isInfoPostMode}}
            <div class="sideloaded-composer-info-hint">
              {{i18n "sideloaded_apps.composer.info_post_hint"}}
            </div>
          {{else}}
            <ApkComposerFields @model={{@outletArgs.model}} />
          {{/if}}
        {{else if this.isTopicAuthor}}
          {{! Author already rated when creating the review }}
        {{else if this.isReviewTopic}}
          <ReplyRatingField
            @model={{@outletArgs.model}}
            @existingRating={{this.existingUserRating}}
          />
        {{/if}}
      </template>
    }
  );

  // ── 4b. COMPOSER: keep Submit reaching our validation ──
  // Core's composer service aborts save() early (and silently) when
  // cantSubmitPost is true — e.g. the auto-generated title is empty (no app
  // name yet) or shorter than min_topic_title_length, or the reply is too
  // short. It then surfaces validation on the native title/reply inputs,
  // which are hidden in our review form, so the user just sees a dead Submit
  // button with no feedback. For the review form we override this so Submit
  // always reaches composerBeforeSave → validateAll(), which renders inline
  // per-field errors and red highlighting. validateAll() stays the real
  // gatekeeper (it rejects the save when required fields are missing), so no
  // empty/short-title topic can slip through.
  api.registerValueTransformer(
    "composer-service-cannot-submit-post",
    ({ value, context }) => {
      const model = context?.model;
      if (
        model?.action === "createTopic" &&
        model?.category?.slug === categorySlug &&
        !getComposerInfoPostMode(model)
      ) {
        return false;
      }
      return value;
    }
  );

  // ── 5. COMPOSER: Validate before save ──────────────
  api.composerBeforeSave(() => {
    const composerService = api.container.lookup("service:composer");
    const model = composerService?.model;

    const modelCategorySlug =
      model?.category?.slug || model?.topic?.category?.slug;
    if (modelCategorySlug !== categorySlug) {
      return Promise.resolve();
    }

    if (model?.action === "createTopic") {
      if (getComposerInfoPostMode(model)) {
        return Promise.resolve();
      }

      if (!triggerValidateAll()) {
        return Promise.reject();
      }

      const data = getPendingApkData();
      if (!data?.is_direct_download) {
        return Promise.resolve();
      }

      return ajax("/sideloaded-apps/compute-checksum", {
        type: "POST",
        data: {
          url: data.apk_link,
          user_checksum: data.apk_checksum || "",
        },
      })
        .then((result) => {
          if (!result.valid_download) {
            const dialog = api.container.lookup("service:dialog");
            dialog.alert(
              result.reason ||
                i18n("sideloaded_apps.link_validation.not_a_download")
            );
            return Promise.reject();
          }

          if (result.user_checksum_match === false && data.apk_checksum) {
            const dialog = api.container.lookup("service:dialog");
            dialog.alert(
              i18n("sideloaded_apps.link_validation.checksum_mismatch")
            );
            return Promise.reject();
          }

          model.set("metaData", {
            ...(model.metaData || {}),
            apk_checksum: result.checksum,
          });
        })
        .catch((err) => {
          if (err && err.jqXHR) {
            const dialog = api.container.lookup("service:dialog");
            const msg =
              err.jqXHR?.responseJSON?.error ||
              err.jqXHR?.responseJSON?.errors?.join(" ") ||
              i18n("sideloaded_apps.link_validation.verification_failed");
            dialog.alert(msg);
          }
          return Promise.reject();
        });
    }

    return Promise.resolve();
  });

  // ── 6. TOPIC VIEW: Review card in first post ───────
  api.renderAfterWrapperOutlet(
    "post-content-cooked-html",
    class SideloadedReviewInPost extends Component {
      static shouldRender(args) {
        return (
          args.post?.post_number === 1 &&
          args.post?.topic?.category?.slug === categorySlug &&
          args.post?.topic?.apk_review
        );
      }

      @tracked _inkappsUrl;

      constructor() {
        super(...arguments);
        document.body.classList.add("sideloaded-apps-topic");
      }

      willDestroy() {
        super.willDestroy(...arguments);
        document.body.classList.remove("sideloaded-apps-topic");
      }

      get currentUser() {
        return api.getCurrentUser();
      }

      get inkappsUrl() {
        return this._inkappsUrl === undefined
          ? this.args.outletArgs?.post?.topic?.apk_review?.inkapps_url
          : this._inkappsUrl;
      }

      @action
      updateInkappsUrl(url) {
        this._inkappsUrl = url;
      }

      get isAuthor() {
        const user = this.currentUser;
        const topicUserId = this.args.outletArgs?.post?.topic?.user_id;
        return user && topicUserId && user.id === topicUserId;
      }

      get userRating() {
        const topicId = this.args.outletArgs?.post?.topic?.id;
        if (topicId && _userRatingsCache[topicId]) {
          return _userRatingsCache[topicId];
        }
        return this.args.outletArgs?.post?.topic?.apk_user_rating;
      }

      @action
      handleRated(rating) {
        const topicId = this.args.outletArgs?.post?.topic?.id;
        if (topicId) {
          _userRatingsCache[topicId] = rating;
        }
      }

      <template>
        <div class="sideloaded-review-outlet">
          <ApkReviewDisplay
            @review={{@outletArgs.post.topic.apk_review}}
            @verification={{@outletArgs.post.topic.apk_verification}}
            @userRating={{this.userRating}}
            @isAuthor={{this.isAuthor}}
            @currentUser={{this.currentUser}}
            @onRated={{this.handleRated}}
            @inkappsUrl={{this.inkappsUrl}}
          />
          {{#if @outletArgs.post.topic.apk_can_manage_inkapps}}
            <ApkInkappsEditor
              @topicId={{@outletArgs.post.topic.id}}
              @url={{this.inkappsUrl}}
              @onChange={{this.updateInkappsUrl}}
            />
          {{/if}}
        </div>
      </template>
    }
  );

  // ── 6b. POST AUTHOR: DEV badge next to the review author's username ──
  // author_is_developer is about the review author, so the badge sits next to
  // their username on the first post (the review). The "__after" pseudo-outlet
  // renders after the poster name without wrapping it — a plain connector on
  // the block-form `post-meta-data-poster-name` outlet would wrap the name.
  api.renderInOutlet(
    "post-meta-data-poster-name__after",
    class SideloadedPosterDevBadge extends Component {
      static shouldRender(args) {
        return (
          args.post?.post_number === 1 &&
          !!args.post?.topic?.apk_review?.author_is_developer
        );
      }

      <template>
        <span
          class="sideloaded-poster-dev-badge"
          title={{i18n "sideloaded_apps.dev_badge_title"}}
        >{{i18n "sideloaded_apps.dev_badge"}}</span>
      </template>
    }
  );

  // ── 7. TOPIC LIST: Add community rating column ────────────────
  const CommunityRatingHeader = <template>
    <SortableColumn
      @sortable={{@sortable}}
      @number="true"
      @order="community_rating"
      @activeOrder={{@activeOrder}}
      @changeSort={{@changeSort}}
      @ascending={{@ascending}}
      @forceName={{i18n "sideloaded_apps.rating.community"}}
    />
  </template>;

  const CommunityRatingItem = <template>
    <td class="num sideloaded-rating-column topic-list-data">
      {{#if @topic.apk_community_count}}
        <span
          class="sideloaded-community-stars"
          title={{i18n
            "sideloaded_apps.rating.plain_average"
            average=(formatRating @topic.apk_community_plain_average)
            count=@topic.apk_community_count
          }}
        >
          ★
          {{formatRating @topic.apk_community_average}}
        </span>
        <span class="sideloaded-community-count">
          ({{@topic.apk_community_count}})
        </span>
      {{else if @topic.apk_app_category}}
        <span class="sideloaded-no-rating">{{i18n
            "sideloaded_apps.rating.no_ratings"
          }}</span>
      {{else}}
        {{! a plain topic cannot be rated: a dash, not "No ratings yet" }}
        <span aria-hidden="true" class="sideloaded-no-rating">-</span>
      {{/if}}
    </td>
  </template>;

  function formatRating(value) {
    return parseFloat(value).toFixed(1);
  }

  // The list has two layouts (review, 11 Dec 2026). The default gives the category, the icon and every badge its
  // own column on desktop and a badge row on mobile. With sideloaded_apps_compact_list_layout on, they sit in the
  // title cell instead and no column is added except the rating.
  const compactList = !!siteSettings.sideloaded_apps_compact_list_layout;
  if (compactList) {
    document.body.classList.add("sideloaded-compact-list");
  }

  function appCategoryLabel(topic) {
    const category = topic?.apk_app_name && topic.apk_app_category;
    return category ? i18n(`sideloaded_apps.categories.${category}`) : null;
  }

  const emptyHeader = (name) => <template>
    <th class="topic-list-data sideloaded-col sideloaded-col--{{name}}"></th>
  </template>;

  const AppCategoryItem = <template>
    <td class="topic-list-data sideloaded-col sideloaded-col--category">
      {{#if (appCategoryLabel @topic)}}
        <span class="sideloaded-app-category-badge">
          {{appCategoryLabel @topic}}
        </span>
      {{/if}}
    </td>
  </template>;

  const AppIconItem = <template>
    <td class="topic-list-data sideloaded-col sideloaded-col--icon">
      {{#if @topic.apk_icon_url}}
        <a
          href={{@topic.url}}
          class="sideloaded-topic-list-icon-link"
          data-topic-id={{@topic.id}}
        >
          <img
            src={{@topic.apk_icon_url}}
            alt=""
            class="sideloaded-topic-list-icon"
          />
        </a>
      {{/if}}
    </td>
  </template>;

  const InkAppsItem = <template>
    <td class="topic-list-data sideloaded-col sideloaded-col--inkapps">
      {{#if @topic.apk_inkapps_url}}
        <ApkInkappsBadge @url={{@topic.apk_inkapps_url}} />
      {{/if}}
    </td>
  </template>;

  const MmdItem = <template>
    <td class="topic-list-data sideloaded-col sideloaded-col--mmd">
      {{#if @topic.apk_mmd_dedicated}}
        <ApkMmdBadge class="sideloaded-topic-list-mmd-badge" />
      {{/if}}
    </td>
  </template>;

  const DevItem = <template>
    <td class="topic-list-data sideloaded-col sideloaded-col--dev">
      {{#if @topic.apk_author_is_developer}}
        <span class="sideloaded-dev-badge">{{i18n
            "sideloaded_apps.dev_badge"
          }}</span>
      {{/if}}
    </td>
  </template>;

  function isAppsListing() {
    const router = api.container.lookup("service:router");
    return !!router.currentURL?.includes(`/c/${categorySlug}`);
  }

  api.registerValueTransformer("topic-list-columns", ({ value: columns }) => {
    if (!isAppsListing()) {
      return columns;
    }

    columns.add(
      "community-rating",
      {
        header: CommunityRatingHeader,
        item: CommunityRatingItem,
      },
      compactList
        ? { after: "posters" }
        : { after: "posters", before: "replies" }
    );

    if (compactList || api.container.lookup("service:site").mobileView) {
      return columns;
    }

    columns.add(
      "apk-category",
      { header: emptyHeader("category"), item: AppCategoryItem },
      { before: "topic" }
    );
    columns.add(
      "apk-icon",
      { header: emptyHeader("icon"), item: AppIconItem },
      { after: "apk-category", before: "topic" }
    );
    columns.add(
      "apk-inkapps",
      { header: emptyHeader("inkapps"), item: InkAppsItem },
      { after: "topic" }
    );
    columns.add(
      "apk-mmd",
      { header: emptyHeader("mmd"), item: MmdItem },
      { after: "apk-inkapps" }
    );
    columns.add(
      "apk-dev",
      { header: emptyHeader("dev"), item: DevItem },
      { after: "apk-mmd", before: "posters" }
    );

    return columns;
  });

  // ── 8. TOPIC LIST (mobile, column layout): app icon instead of the avatar
  // (blank when the app has none), badges under the title. Desktop renders
  // these as columns (see the transformer above).
  api.renderInOutlet(
    "topic-list-item-mobile-avatar",
    class SideloadedMobileAppIcon extends Component {
      static shouldRender(args) {
        return !compactList && !!args.topic?.apk_app_name;
      }

      <template>
        {{#if @outletArgs.topic.apk_icon_url}}
          <a
            href={{@outletArgs.topic.url}}
            class="sideloaded-topic-list-icon-link"
            data-topic-id={{@outletArgs.topic.id}}
          >
            <img
              src={{@outletArgs.topic.apk_icon_url}}
              alt=""
              class="sideloaded-topic-list-icon"
            />
          </a>
        {{else}}
          <span class="sideloaded-topic-list-icon-blank"></span>
        {{/if}}
      </template>
    }
  );

  api.renderInOutlet(
    "topic-list-main-link-bottom",
    class SideloadedMobileAppBadges extends Component {
      static shouldRender(args, _context, owner) {
        return (
          !compactList &&
          !!args.topic?.apk_app_name &&
          owner.lookup("service:site").mobileView
        );
      }

      <template>
        <div class="sideloaded-mobile-badges">
          {{#if (appCategoryLabel @outletArgs.topic)}}
            <span class="sideloaded-app-category-badge">
              {{appCategoryLabel @outletArgs.topic}}
            </span>
          {{/if}}
          {{#if @outletArgs.topic.apk_inkapps_url}}
            <ApkInkappsBadge @url={{@outletArgs.topic.apk_inkapps_url}} />
          {{/if}}
          {{#if @outletArgs.topic.apk_mmd_dedicated}}
            <ApkMmdBadge class="sideloaded-topic-list-mmd-badge" />
          {{/if}}
          {{#if @outletArgs.topic.apk_author_is_developer}}
            <span class="sideloaded-dev-badge">{{i18n
                "sideloaded_apps.dev_badge"
              }}</span>
          {{/if}}
        </div>
      </template>
    }
  );

  // ── 8a. TOPIC LIST (compact layout): Category -> badges -> Logo in the title cell ──
  api.renderInOutlet(
    "topic-list-before-link",
    class SideloadedAppListBadge extends Component {
      static shouldRender(args) {
        return compactList && !!args.topic?.apk_app_name;
      }

      get topic() {
        return this.args.outletArgs?.topic;
      }

      get topicUrl() {
        return this.topic?.url;
      }

      get appCategory() {
        const cat = this.topic?.apk_app_category;
        if (!cat) {
          return null;
        }
        return i18n(`sideloaded_apps.categories.${cat}`);
      }

      get iconUrl() {
        return this.topic?.apk_icon_url;
      }

      get isDeveloper() {
        return !!this.topic?.apk_author_is_developer;
      }

      get isMmd() {
        return !!this.topic?.apk_mmd_dedicated;
      }

      get inkappsUrl() {
        return this.topic?.apk_inkapps_url;
      }

      <template>
        {{! Order: category app -> logo -> dev badge (topic name from core, then rating in after-title) }}
        {{#if this.appCategory}}
          <span class="sideloaded-app-category-badge">
            {{this.appCategory}}
          </span>
        {{/if}}
        {{#if this.inkappsUrl}}
          <ApkInkappsBadge @url={{this.inkappsUrl}} />
        {{/if}}
        {{#if this.isMmd}}
          <ApkMmdBadge class="sideloaded-topic-list-mmd-badge" />
        {{/if}}
        {{#if this.isDeveloper}}
          <span class="sideloaded-dev-badge">{{i18n
              "sideloaded_apps.dev_badge"
            }}</span>
        {{/if}}
        {{#if this.iconUrl}}
          <a
            href={{this.topicUrl}}
            class="sideloaded-topic-list-icon-link"
            data-topic-id={{this.topic.id}}
          >
            <img
              src={{this.iconUrl}}
              alt=""
              class="sideloaded-topic-list-icon"
            />
          </a>
        {{/if}}
      </template>
    }
  );

  // ── 8b. TOPIC LIST: "Updated" label after the title ──
  // A small inline label for the days after a new version or file. A new
  // version also bumps the topic.
  api.renderInOutlet(
    "topic-list-after-title",
    class SideloadedUpdatedBadge extends Component {
      static shouldRender(args) {
        const days = siteSettings.sideloaded_apps_updated_badge_days;
        const updatedAt = args.topic?.apk_version_updated_at;
        if (!days || !updatedAt) {
          return false;
        }
        return Date.now() - new Date(updatedAt).getTime() < days * 86_400_000;
      }

      get date() {
        return shortDate(this.args.outletArgs.topic.apk_version_updated_at);
      }

      <template>
        <span
          class="sideloaded-updated-badge"
          title={{i18n "sideloaded_apps.updated_badge_title" date=this.date}}
        >{{i18n "sideloaded_apps.updated_badge" date=this.date}}</span>
      </template>
    }
  );

  // ── 9b. REVIEW QUEUE: Show full review data ─────────
  api.renderInOutlet(
    "after-reviewable-queued-post-body",
    class SideloadedReviewablePreview extends Component {
      static shouldRender(args) {
        return !!args.model?.apk_review_data;
      }

      get data() {
        return this.args.outletArgs?.model?.apk_review_data;
      }

      get categoryLabel() {
        const cat = this.data?.app_category;
        if (!cat) {
          return null;
        }
        return i18n(`sideloaded_apps.categories.${cat}`);
      }

      get stars() {
        const r = this.data?.author_rating || 0;
        return "★".repeat(r) + "☆".repeat(5 - r);
      }

      get hasScreenshots() {
        return this.data?.screenshot_urls?.length > 0;
      }

      <template>
        <div class="sideloaded-reviewable-preview">
          <h4 class="sideloaded-reviewable-preview__title">
            {{i18n "sideloaded_apps.title"}}
          </h4>

          <div class="sideloaded-reviewable-preview__grid">
            <div class="sideloaded-reviewable-preview__item">
              <span class="sideloaded-reviewable-preview__label">{{i18n
                  "sideloaded_apps.form.app_name"
                }}</span>
              <span class="sideloaded-reviewable-preview__value">
                {{#if this.data.icon_url}}
                  <img
                    src={{this.data.icon_url}}
                    alt=""
                    class="sideloaded-reviewable-preview__icon"
                  />
                {{/if}}
                {{this.data.app_name}}
                {{#if this.data.author_is_developer}}
                  <span class="sideloaded-dev-badge">{{i18n
                      "sideloaded_apps.dev_badge"
                    }}</span>
                {{/if}}
                {{#if this.data.mmd_dedicated}}
                  <ApkMmdBadge @showLabel={{true}} />
                {{/if}}
              </span>
            </div>

            <div class="sideloaded-reviewable-preview__item">
              <span class="sideloaded-reviewable-preview__label">{{i18n
                  "sideloaded_apps.form.app_category"
                }}</span>
              <span
                class="sideloaded-reviewable-preview__value"
              >{{this.categoryLabel}}</span>
            </div>

            <div class="sideloaded-reviewable-preview__item">
              <span class="sideloaded-reviewable-preview__label">{{i18n
                  "sideloaded_apps.form.apk_version"
                }}</span>
              <span
                class="sideloaded-reviewable-preview__value"
              >{{this.data.apk_version}}</span>
            </div>

            <div class="sideloaded-reviewable-preview__item">
              <span class="sideloaded-reviewable-preview__label">{{i18n
                  "sideloaded_apps.form.apk_link"
                }}</span>
              <a
                href={{this.data.apk_link}}
                target="_blank"
                rel="noopener noreferrer"
                class="sideloaded-reviewable-preview__link"
              >{{this.data.apk_link}}</a>
            </div>

            {{#if this.data.author_rating}}
              <div class="sideloaded-reviewable-preview__item">
                <span class="sideloaded-reviewable-preview__label">{{i18n
                    "sideloaded_apps.form.author_rating"
                  }}</span>
                <span
                  class="sideloaded-reviewable-preview__stars"
                >{{this.stars}}</span>
              </div>
            {{/if}}

            {{#if this.data.apk_checksum}}
              <div class="sideloaded-reviewable-preview__item">
                <span class="sideloaded-reviewable-preview__label">{{i18n
                    "sideloaded_apps.form.checksum"
                  }}</span>
                <code
                  class="sideloaded-reviewable-preview__checksum"
                >{{this.data.apk_checksum}}</code>
              </div>
            {{/if}}
          </div>

          {{#if this.data.app_description}}
            <div class="sideloaded-reviewable-preview__section">
              <span class="sideloaded-reviewable-preview__label">{{i18n
                  "sideloaded_apps.form.description"
                }}</span>
              <p
                class="sideloaded-reviewable-preview__text"
              >{{this.data.app_description}}</p>
            </div>
          {{/if}}

          {{#if this.data.known_issues}}
            <div class="sideloaded-reviewable-preview__section">
              <span class="sideloaded-reviewable-preview__label">{{i18n
                  "sideloaded_apps.form.known_issues"
                }}</span>
              <p
                class="sideloaded-reviewable-preview__text"
              >{{this.data.known_issues}}</p>
            </div>
          {{/if}}

          {{#if this.hasScreenshots}}
            <div class="sideloaded-reviewable-preview__section">
              <span class="sideloaded-reviewable-preview__label">{{i18n
                  "sideloaded_apps.form.screenshots"
                }}</span>
              <div class="sideloaded-reviewable-preview__screenshots">
                {{#each this.data.screenshot_urls as |url|}}
                  <img
                    src={{url}}
                    alt="Screenshot"
                    class="sideloaded-reviewable-preview__screenshot"
                    loading="lazy"
                  />
                {{/each}}
              </div>
            </div>
          {{/if}}
        </div>
      </template>
    }
  );

  // ── 9. BODY CLASS for category ─────────────────────
  api.onPageChange((url) => {
    if (url.includes(`/c/${categorySlug}`)) {
      document.body.classList.add("sideloaded-apps-category");
    } else {
      document.body.classList.remove("sideloaded-apps-category");
    }

    if (url.includes("/t/")) {
      clearPendingApkData();
    }
  });
});

// ── Reply Rating Field (inline component) ────────────
class ReplyRatingField extends Component {
  @tracked rating = 0;
  @tracked _justRated = false;

  constructor() {
    super(...arguments);
    document.body.classList.add("sideloaded-reply-composer");
  }

  willDestroy() {
    super.willDestroy(...arguments);
    document.body.classList.remove("sideloaded-reply-composer");
  }

  get hasExistingRating() {
    return !!this.args.existingRating || this._justRated;
  }

  get displayRating() {
    if (this._justRated) {
      return this.rating;
    }
    if (this.args.existingRating) {
      return this.args.existingRating;
    }
    return this.rating;
  }

  @action
  setRating(value) {
    this.rating = value;
    this._justRated = true;
    const model = this.args.model;
    if (model) {
      model.set("metaData", {
        ...(model.metaData || {}),
        apk_rating: value,
      });

      const topicId = model.topic?.id;
      if (topicId) {
        _userRatingsCache[topicId] = value;
      }
    }
  }

  <template>
    <div class="sideloaded-reply-rating">
      <label class="sideloaded-reply-rating__label">
        {{i18n "sideloaded_apps.reply_rating.title"}}
      </label>
      <ApkStarRating
        @rating={{this.displayRating}}
        @interactive={{true}}
        @onRate={{this.setRating}}
      />
      {{#if this.hasExistingRating}}
        <span class="sideloaded-reply-rating__help">
          {{i18n "sideloaded_apps.reply_rating.change_rating"}}
        </span>
      {{else}}
        <span class="sideloaded-reply-rating__help">
          {{i18n "sideloaded_apps.reply_rating.help"}}
        </span>
      {{/if}}
    </div>
  </template>
}
