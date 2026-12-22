<script setup lang="ts">
import { computed } from 'vue';
import { useRoute, withBase } from 'vitepress';

const route = useRoute();
const showFooter = computed(() => route.path.includes('/announcements/'));
</script>

<template>
  <footer v-if="showFooter" class="author-support-footer">
    <p class="author-support-text">
      OpenCAD is a solo Apache-2.0 project that merges B-Rep, CSG, and implicit fields with zero cloud and zero GPU.
    </p>
    <div class="author-support-links">
      <a href="https://github.com/sponsors/hassaanmaqsood" target="_blank" rel="noopener">GitHub Sponsors</a>
      <!-- TODO: Replace href with your Buy Me a Coffee URL. -->
      <a :href="withBase('/sponsor')">Buy Me a Coffee</a>
      <a :href="withBase('/work-with-me')">Work With Me</a>
    </div>
  </footer>
</template>

<style scoped>
.author-support-footer {
  margin-top: 2.5rem;
  padding-top: 1.25rem;
  border-top: 1px solid var(--vp-c-divider);
  display: flex;
  flex-wrap: wrap;
  align-items: baseline;
  justify-content: space-between;
  gap: 0.75rem 1.5rem;
  font-size: 0.875rem;
  line-height: 1.5;
  color: var(--vp-c-text-2);
}

.author-support-text {
  margin: 0;
  max-width: 52ch;
  overflow-wrap: anywhere;
}

.author-support-links {
  display: flex;
  flex-wrap: wrap;
  gap: 0.5rem 1.15rem;
}

.author-support-links a {
  color: var(--vp-c-brand-1);
  text-decoration: none;
  white-space: nowrap;
}

.author-support-links a:hover {
  text-decoration: underline;
}

@media (max-width: 640px) {
  .author-support-footer {
    flex-direction: column;
    align-items: flex-start;
  }

  .author-support-links {
    flex-direction: column;
    gap: 0.4rem;
  }
}
</style>
